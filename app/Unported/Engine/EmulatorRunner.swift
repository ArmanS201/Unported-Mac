// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import AppKit
import GameController
import Observation
import os

/// Drives a libretro core: opens the dylib, loads the ROM, runs retro_run() on
/// a paced background timer, and surfaces each fresh frame as a CGImage that
/// SwiftUI/AppKit can blit. Keyboard input is forwarded into the core's joypad
/// bitset. Audio + gamepad are stubbed for phase 1.
@MainActor
@Observable
final class EmulatorRunner {
    enum State: Equatable {
        case idle
        case loading
        case running
        case failed(String)
        case finished
    }
    var state: State = .idle

    /// Latest frame, ready to display. Replaced on the main actor after every
    /// run() that produced a new frame.
    var currentFrame: CGImage?
    /// True when this core renders on the GPU (Vulkan); the player then shows a
    /// Metal layer fed by `currentMetalTexture` instead of `currentFrame`.
    var isHardwareRendered: Bool { coreSpec.prefersHardwareRender }
    /// id<MTLTexture> of the latest HW-rendered frame (from the Vulkan bridge), or nil.
    var currentMetalTexture: UnsafeMutableRawPointer?
    /// The core's native resolution (used by the view to size the canvas).
    var nativeSize: CGSize = .zero
    /// Title shown by the player window.
    let title: String
    /// Transient HUD message (e.g. String(localized: "State saved")), auto-cleared after a beat.
    var statusMessage: String?

    // MARK: Internals

    private let romURL: URL
    private let coreSpec: LibretroCoreSpec
    /// nonisolated(unsafe) — only the timer queue touches `core` and `joypad`;
    /// we keep state crossings narrow and explicit.
    private var core: LibretroCore?
    private var audio: EmulatorAudio?
    /// Shared Vulkan context for HW-render cores; retained for the core's lifetime.
    private var vulkan: VulkanContext?
    private var timer: DispatchSourceTimer?
    /// Token for the gamepad connect/disconnect notification observer, so we
    /// can remove it cleanly in stop().
    private var gamepadObservers: [NSObjectProtocol] = []
    /// Buttons we installed `pressedChangedHandler`s on. Tracked so stop() can
    /// clear them: the handler is retained by the long-lived GCController (it
    /// outlives this window), so leaving it set would keep this runner alive and
    /// firing after the player window closes.
    private var boundButtons: [GCControllerButtonInput] = []
    /// This core's input mapping (keyboard + gamepad), loaded at start.
    private var mapping = InputMapping.default
    /// Reverse keyboard lookup built from `mapping`: macOS key code → joypad mask.
    private var keyMasks: [UInt16: UInt32] = [:]
    /// Latest touch state from the player view (DS bottom screen), libretro range.
    private var pointerX: Int16 = 0
    private var pointerY: Int16 = 0
    private var pointerPressed = false
    /// Bitset shared with the core. Written from the main actor on key events,
    /// read from the timer queue right before retro_run. A lock-holding value
    /// (Sendable, stored as `let`), so it needs no `nonisolated(unsafe)`.
    nonisolated private let pendingJoypad = OSAllocatedUnfairLock(initialState: UInt32(0))
    /// Guards against piling up frame Tasks: a tick is dropped while the previous
    /// frame is still being processed on the main actor (true under main-thread load).
    nonisolated private let frameInFlight = OSAllocatedUnfairLock(initialState: false)
    private let queue = DispatchQueue(label: "unported.emulator", qos: .userInteractive)

    init(rom: URL, core: LibretroCoreSpec) {
        self.romURL = rom
        self.coreSpec = core
        self.title = rom.deletingPathExtension().lastPathComponent
    }

    // MARK: Lifecycle

    /// Make sure the core is downloaded, then load the ROM and start the loop.
    func start() async {
        state = .loading
        // Single global callback slot → only one emulated game at a time. Checked
        // before the (possibly long) core download so a second window neither
        // downloads the same core concurrently nor binds the slot later.
        guard !LibretroCore.isCoreActive else {
            state = .failed(String(localized: "Only one emulated game can run at a time. Close the other game window."))
            return
        }
        guard let dylib = await EmulatorCoreManager.shared.ensure(coreSpec) else {
            if state == .loading {
                state = .failed(EmulatorCoreManager.shared.lastErrorText ?? String(localized: "Could not download the core."))
            }
            return
        }
        // The window may have been closed while the core was fetched: `stop()` then
        // already ran (state is `.finished`) and nothing must be started.
        guard !Task.isCancelled, state == .loading else { return }
        let systemDir = EmulatorCoreManager.systemDir
        let saveDir = EmulatorCoreManager.savesDir.appendingPathComponent(coreSpec.id, isDirectory: true)
        // For HW-render cores, bring up a shared Vulkan (MoltenVK) context first.
        var vkHandle: OpaquePointer? = nil
        if coreSpec.prefersHardwareRender {
            if let vk = await VulkanContext.make() {
                guard !Task.isCancelled, state == .loading else { return }   // closed meanwhile
                vulkan = vk
                vkHandle = vk.rawHandle
            } else {
                state = .failed(String(localized: "Could not initialize Vulkan (MoltenVK) for this core."))
                return
            }
        }
        guard let c = LibretroCore(dylib: dylib, systemDirectory: systemDir, saveDirectory: saveDir,
                                   variableOverrides: coreSpec.variableOverrides,
                                   vulkan: vkHandle) else {
            state = .failed(String(localized: "The libretro core could not be loaded (missing symbols)."))
            return
        }
        // Single global callback slot → only one emulated game at a time. Checked
        // here (no await before c.start()) so two windows can't both bind it.
        guard !LibretroCore.isCoreActive else {
            state = .failed(String(localized: "Only one emulated game can run at a time. Close the other game window."))
            return
        }
        c.start()
        guard c.loadGame(at: romURL) else {
            c.shutdown()
            state = .failed(String(localized: "The core refused the ROM (\(romURL.lastPathComponent))."))
            return
        }
        self.core = c
        self.nativeSize = CGSize(width: c.baseWidth, height: c.baseHeight)

        // Audio: build a sink at the core's native rate and route the libretro
        // callback through it.
        let out = EmulatorAudio(sampleRate: c.sampleRate > 0 ? c.sampleRate : 32000)
        out.start()
        c.audioSink = { [weak out] ptr, frames in out?.push(ptr, frames: frames) }
        self.audio = out

        // Restore SRAM from disk if present (battery-backed cartridge memory).
        loadSaveRAM(into: c)

        // Load this system's input mapping and build the key-code → joypad lookup.
        mapping = InputMappingStore.shared.mapping(for: coreSpec.id)
        keyMasks = [:]
        for button in PadButton.allCases {
            // `input_mappings.json` is user-editable: an out-of-range code must not trap.
            if let code = mapping.keyCode(for: button), let key = UInt16(exactly: code) {
                keyMasks[key] = 1 << button.libretroBit
            }
        }

        // Plug in any gamepads already connected and listen for hot-plugs.
        attachGamepads()

        startTimer(fps: c.fps > 0 ? c.fps : 60)
        state = .running
        if c.supportsSaveStates { flash(String(localized: "F2: save state · F4: load")) }
    }

    /// Stop the loop and tear down the core. Safe to call multiple times.
    func stop() {
        timer?.cancel()
        timer = nil
        if let c = core { persistSaveRAM(from: c) }
        audio?.stop()
        audio = nil
        // The texture belongs to the Vulkan context released just below; a view
        // re-evaluated after `state` changes must not touch a freed one.
        currentMetalTexture = nil
        core?.shutdown()
        core = nil
        vulkan = nil   // releases the shared Vulkan device (deinit → unported_vk_destroy)
        for o in gamepadObservers { NotificationCenter.default.removeObserver(o) }
        gamepadObservers.removeAll()
        for b in boundButtons { b.pressedChangedHandler = nil }
        boundButtons.removeAll()
        state = .finished
    }

    // MARK: - Save RAM persistence
    //
    // We store one .srm file per ROM, in
    // ~/Library/Application Support/Unported/Saves/<core>/<rom-basename>.srm.
    // Loaded once at start (after retro_load_game has provided the buffer)
    // and rewritten on stop. Cores that don't expose memory (e.g. arcade
    // ROMs) get an empty Data, which we skip.

    private var saveRAMURL: URL {
        let dir = EmulatorCoreManager.savesDir.appendingPathComponent(coreSpec.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = romURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(base).srm")
    }

    private func loadSaveRAM(into core: LibretroCore) {
        guard let data = try? Data(contentsOf: saveRAMURL) else { return }
        core.restoreSaveRAM(data)
    }

    private func persistSaveRAM(from core: LibretroCore) {
        let data = core.saveRAMSnapshot()
        guard !data.isEmpty else { return }
        try? data.write(to: saveRAMURL, options: .atomic)
    }

    // MARK: - Save-states
    //
    // One quick-save slot per ROM, alongside the .srm:
    // ~/Library/Application Support/Unported/Saves/<core>/<rom-basename>.state.
    // F2 snapshots the full machine, F4 restores it (RetroArch convention).

    private var saveStateURL: URL {
        let dir = EmulatorCoreManager.savesDir.appendingPathComponent(coreSpec.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = romURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(base).state")
    }

    /// Snapshot the running game to the quick-save slot.
    func saveState() {
        guard let core else { return }
        guard core.supportsSaveStates, let data = core.saveState() else {
            flash(String(localized: "Save states are not supported by this core"))
            return
        }
        do {
            try data.write(to: saveStateURL, options: .atomic)
            flash(String(localized: "State saved"))
        } catch {
            flash(String(localized: "Could not save the state"))
        }
    }

    /// Restore the quick-save slot into the running game.
    func loadState() {
        guard let core else { return }
        guard let data = try? Data(contentsOf: saveStateURL) else {
            flash(String(localized: "No saved state"))
            return
        }
        flash(core.loadState(data) ? String(localized: "State loaded") : String(localized: "Could not load the state"))
    }

    /// Show a transient HUD message, clearing it after a short delay (unless a
    /// newer message replaced it in the meantime).
    private func flash(_ message: String) {
        statusMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if self?.statusMessage == message { self?.statusMessage = nil }
        }
    }

    // MARK: - Gamepad input
    //
    // GameController.framework handles MFi + Xbox / PS / Switch Pro out of the
    // box on modern macOS. We poll the extendedGamepad's button state each
    // frame (the polling happens implicitly because `joypad` is read just
    // before retro_run in tick()), but we also attach value handlers so the
    // bitset is updated immediately on press/release.

    private func attachGamepads() {
        for c in GCController.controllers() { bind(controller: c) }
        let center = NotificationCenter.default
        gamepadObservers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            Task { @MainActor in self?.bind(controller: controller) }
        })
        gamepadObservers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { _ in
            // Nothing to release — the value handler captures GCControllerButton
            // weakly via the gamepad object; once GameController drops the
            // controller the closures stop firing.
        })
    }

    private func bind(controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        // Drive each console button from the physical input the mapping assigns it.
        for console in PadButton.allCases {
            guard let input = mapping.gamepadInput(for: console),
                  let button = input.button(on: pad) else { continue }
            let bit = console.libretroBit
            // Weak capture so the long-lived GCController doesn't retain this
            // runner via the handler; stop() also clears these explicitly.
            button.pressedChangedHandler = { [weak self] _, _, pressed in
                self?.setGamepadButton(bit: bit, pressed: pressed)
            }
            boundButtons.append(button)
        }
    }

    private func setGamepadButton(bit: UInt32, pressed: Bool) {
        let mask: UInt32 = 1 << bit
        pendingJoypad.withLock { if pressed { $0 |= mask } else { $0 &= ~mask } }
    }

    // MARK: Input — forward keyboard events into the joypad bitset, using the
    // per-core key mapping built in start() (defaults: Z/X = B/A, A/S = Y/X,
    // Q/W = L/R, arrows = D-pad, Return = Start, Space = Select).
    func handleKey(event: NSEvent, pressed: Bool) {
        // Save-state shortcuts fire once on key-down and never reach the joypad.
        if pressed {
            switch event.keyCode {
            case 120: saveState(); return   // F2 → quick-save
            case 118: loadState(); return   // F4 → quick-load
            default: break
            }
        }
        guard let mask = keyMasks[event.keyCode] else { return }
        pendingJoypad.withLock { if pressed { $0 |= mask } else { $0 &= ~mask } }
    }

    // MARK: Analog stick + touch
    //
    // The analog stick (N64) is polled from the first connected gamepad each
    // frame; the touch pointer (DS) is pushed from the player view's mouse.

    /// Copy the current analog-stick and touch state into the core, just before
    /// retro_run reads it via the input_state callback.
    private func feedAnalogAndPointer(into core: LibretroCore) {
        if let pad = GCController.controllers().first?.extendedGamepad {
            core.analogLeftX  = Self.axis(pad.leftThumbstick.xAxis.value)
            core.analogLeftY  = Self.axis(-pad.leftThumbstick.yAxis.value)   // GC up is +, libretro up is −
            core.analogRightX = Self.axis(pad.rightThumbstick.xAxis.value)
            core.analogRightY = Self.axis(-pad.rightThumbstick.yAxis.value)
        }
        core.pointerX = pointerX
        core.pointerY = pointerY
        core.pointerPressed = pointerPressed
    }

    /// Convert a −1…1 gamepad axis to libretro's −32767…32767 range.
    private static func axis(_ v: Float) -> Int16 {
        Int16((max(-1, min(1, v)) * 32767).rounded())
    }

    /// Update the touch pointer from a normalized (0…1, top-left origin) location
    /// in the game canvas. Called by the player view on mouse down/drag/up.
    func handlePointer(normalized p: CGPoint, pressed: Bool) {
        func coord(_ n: CGFloat) -> Int16 {
            Int16((max(0, min(1, n)) * 2 - 1) * 32767)
        }
        pointerX = coord(p.x)
        pointerY = coord(p.y)
        pointerPressed = pressed
    }

    // MARK: Timer

    private func startTimer(fps: Double) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / fps
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        t.resume()
        self.timer = t
    }

    nonisolated private func tick() {
        // Drop this frame if the previous one is still in flight on the main
        // actor — otherwise a lagging main thread would queue Tasks unboundedly.
        let busy = frameInFlight.withLock { busy in
            defer { busy = true }
            return busy
        }
        if busy { return }

        // Take a stable snapshot of the joypad bitset under the runner lock —
        // the core reads it during retro_run via the input_state callback.
        let snapshot = pendingJoypad.withLock { $0 }
        // Hop to the main actor for the core call to keep all libretro work
        // single-threaded (cores assume single-threaded ownership in retro_run).
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.endFrame() }
            guard let core = self.core else { return }
            core.joypad = snapshot
            self.feedAnalogAndPointer(into: core)
            core.runFrame()
            if self.isHardwareRendered {
                // HW frame lives in a VkImage; pull its exported MTLTexture to display.
                if let vk = self.vulkan {
                    self.currentMetalTexture = unported_vk_current_metal_texture(vk.rawHandle)
                }
            } else if let frame = core.pendingFrame, let cg = Self.makeCGImage(from: frame) {
                self.currentFrame = cg
            }
        }
    }

    /// Clear the in-flight guard so the next tick can dispatch a frame.
    nonisolated private func endFrame() {
        frameInFlight.withLock { $0 = false }
    }

    /// Wrap the BGRA8 framebuffer in a CGImage we can hand to NSImage / CALayer.
    /// The image holds a copy of the bytes, so the next frame can overwrite the
    /// runner's buffer without breaking the previously published image.
    /// Device RGB colorspace, built once — `makeCGImage` runs on every frame.
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    private static func makeCGImage(from frame: LibretroVideoFrame) -> CGImage? {
        let w = frame.width, h = frame.height
        let bytesPerRow = w * 4
        guard let provider = CGDataProvider(data: Data(frame.bgraBytes) as CFData) else { return nil }
        return CGImage(width: w, height: h,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: rgbColorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }
}

// MARK: - Last error text helper for the manager (UI-friendly)

extension EmulatorCoreManager {
    var lastErrorText: String? {
        if case .failed(let m) = phase { return m }
        return nil
    }
}
