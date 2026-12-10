// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

// MARK: - Libretro C ABI (minimal subset needed to run a core)
//
// A libretro core is a single .dylib that exposes a fixed set of C symbols
// (retro_init, retro_load_game, retro_run, …) plus accepts five callbacks the
// frontend supplies (environment, video_refresh, audio_sample, audio_sample_batch,
// input_poll, input_state). The frontend drives the loop: call retro_run() once
// per frame, the core synchronously invokes video/audio/input callbacks during
// that call, then returns. The whole API is C — we bridge it with @convention(c)
// function pointers and a singleton dispatcher (Swift closures can't capture state
// into C callbacks, so the callbacks forward to LibretroCore.active).

/// Pixel format the core writes into the video buffer (set via SET_PIXEL_FORMAT).
enum LibretroPixelFormat: Int32 {
    case xrgb1555 = 0   // 16-bit, legacy default
    case xrgb8888 = 1   // 32-bit, what we ask for
    case rgb565   = 2   // 16-bit, GBA/DS default
}

/// Libretro environment commands we care about. The core calls our environment
/// callback with one of these; we either fulfil the request or return false.
private struct LibretroEnv {
    static let SET_PIXEL_FORMAT: UInt32 = 10
    static let SET_HW_RENDER: UInt32 = 14
    // EXPERIMENTAL (0x10000) | id — values confirmed against libretro.h.
    static let GET_HW_RENDER_INTERFACE: UInt32 = 0x10000 | 41
    static let SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE: UInt32 = 0x10000 | 43
    static let GET_SYSTEM_DIRECTORY: UInt32 = 9
    static let GET_SAVE_DIRECTORY: UInt32 = 31
    static let GET_LOG_INTERFACE: UInt32 = 27
    static let GET_VARIABLE: UInt32 = 15
    static let SET_VARIABLES: UInt32 = 16
    static let GET_VARIABLE_UPDATE: UInt32 = 17
    static let GET_LANGUAGE: UInt32 = 39
    static let SET_SUPPORT_NO_GAME: UInt32 = 18
}

/// Libretro joypad button ids (RETRO_DEVICE_ID_JOYPAD_*).
struct LibretroButton {
    static let b: UInt32 = 0
    static let y: UInt32 = 1
    static let select: UInt32 = 2
    static let start: UInt32 = 3
    static let up: UInt32 = 4
    static let down: UInt32 = 5
    static let left: UInt32 = 6
    static let right: UInt32 = 7
    static let a: UInt32 = 8
    static let x: UInt32 = 9
    static let l: UInt32 = 10
    static let r: UInt32 = 11
    static let l2: UInt32 = 12   // N64 Z trigger maps here
    static let r2: UInt32 = 13
    static let l3: UInt32 = 14   // stick clicks
    static let r3: UInt32 = 15
}

private let RETRO_DEVICE_JOYPAD: UInt32 = 1
private let RETRO_DEVICE_ANALOG: UInt32 = 5
private let RETRO_DEVICE_POINTER: UInt32 = 6
// Analog: which stick (index) and which axis (id).
private let RETRO_DEVICE_INDEX_ANALOG_LEFT: UInt32 = 0
private let RETRO_DEVICE_INDEX_ANALOG_RIGHT: UInt32 = 1
private let RETRO_DEVICE_ID_ANALOG_X: UInt32 = 0
private let RETRO_DEVICE_ID_ANALOG_Y: UInt32 = 1
// Pointer: touch coordinates + pressed flag (used by the DS bottom screen).
private let RETRO_DEVICE_ID_POINTER_X: UInt32 = 0
private let RETRO_DEVICE_ID_POINTER_Y: UInt32 = 1
private let RETRO_DEVICE_ID_POINTER_PRESSED: UInt32 = 2

/// retro_variable passed to GET_VARIABLE: the core hands us a key, we point its
/// `value` at our stored C-string (used to force e.g. a software renderer).
private struct RetroVariable {
    var key: UnsafePointer<CChar>?
    var value: UnsafePointer<CChar>?
}

/// One decoded video frame the core just produced — handed to the frontend
/// during retro_run().
struct LibretroVideoFrame {
    let width: Int
    let height: Int
    /// Tightly-packed BGRA8 bytes (we always convert into BGRA8888 host-endian
    /// so the player view can blit them directly into a CGImage).
    let bgraBytes: [UInt8]
}

/// retro_game_info passed to retro_load_game. Mirrors the C layout exactly.
private struct RetroGameInfo {
    var path: UnsafePointer<CChar>?
    var data: UnsafeRawPointer?
    var size: Int
    var meta: UnsafePointer<CChar>?
}

/// retro_system_av_info passed back by retro_get_system_av_info.
private struct RetroGameGeometry {
    var base_width: UInt32
    var base_height: UInt32
    var max_width: UInt32
    var max_height: UInt32
    var aspect_ratio: Float
}
private struct RetroSystemTiming {
    var fps: Double
    var sample_rate: Double
}
private struct RetroSystemAVInfo {
    var geometry: RetroGameGeometry
    var timing: RetroSystemTiming
}

/// A loaded libretro core. One instance at a time (the C callbacks below dispatch
/// to whichever core is currently `active`); we set active around load/run/unload.
final class LibretroCore {
    // MARK: dlopen handle + resolved symbols

    private let handle: UnsafeMutableRawPointer

    // Each retro_* function is exposed by the dylib. We resolve them once at init
    // and store the typed function pointers.
    private let retro_init: @convention(c) () -> Void
    private let retro_deinit: @convention(c) () -> Void
    private let retro_set_environment: @convention(c) (@convention(c) (UInt32, UnsafeMutableRawPointer?) -> Bool) -> Void
    private let retro_set_video_refresh: @convention(c) (@convention(c) (UnsafeRawPointer?, UInt32, UInt32, Int) -> Void) -> Void
    private let retro_set_audio_sample: @convention(c) (@convention(c) (Int16, Int16) -> Void) -> Void
    private let retro_set_audio_sample_batch: @convention(c) (@convention(c) (UnsafePointer<Int16>?, Int) -> Int) -> Void
    private let retro_set_input_poll: @convention(c) (@convention(c) () -> Void) -> Void
    private let retro_set_input_state: @convention(c) (@convention(c) (UInt32, UInt32, UInt32, UInt32) -> Int16) -> Void
    // @convention(c) only permits ObjC-representable parameter types, which
    // rules out typed pointers to Swift structs (even POD ones). We type the
    // pointer-bearing entry points as raw pointers and cast at the call site.
    private let retro_load_game: @convention(c) (UnsafeRawPointer?) -> Bool
    private let retro_unload_game: @convention(c) () -> Void
    private let retro_run: @convention(c) () -> Void
    private let retro_get_system_av_info: @convention(c) (UnsafeMutableRawPointer?) -> Void
    // Memory access (used to persist save RAM across sessions).
    private let retro_get_memory_data: @convention(c) (UInt32) -> UnsafeMutableRawPointer?
    private let retro_get_memory_size: @convention(c) (UInt32) -> Int
    // Full machine-state serialization (save-states). Optional: a core that
    // doesn't implement these still loads — saveState() just returns nil.
    private let retro_serialize_size: (@convention(c) () -> Int)?
    private let retro_serialize: (@convention(c) (UnsafeMutableRawPointer?, Int) -> Bool)?
    private let retro_unserialize: (@convention(c) (UnsafeRawPointer?, Int) -> Bool)?

    // MARK: Public state observed by the runner

    /// Latest frame produced by the core. Replaced every retro_run() that
    /// painted a new frame (sometimes the core skips frames — then nil here
    /// after a run().)
    private(set) var pendingFrame: LibretroVideoFrame?
    /// Native pixel format the core wrote into pendingFrame. We always convert
    /// to BGRA8 in the callback, so consumers don't care, but we keep it for
    /// debugging.
    private(set) var pixelFormat: LibretroPixelFormat = .rgb565
    /// AV info pulled after load_game (fps, sample rate, native resolution).
    private(set) var fps: Double = 60
    private(set) var sampleRate: Double = 32000
    private(set) var baseWidth: Int = 0
    private(set) var baseHeight: Int = 0

    /// Pressed-button bitset, indexed by RETRO_DEVICE_ID_JOYPAD_*. The runner
    /// writes here from a keyboard / gamepad observer; the core reads via the
    /// input_state callback during retro_run.
    var joypad: UInt32 = 0
    /// Analog stick axes in libretro range (-32767…32767). Left stick drives the
    /// N64 control stick; written by the runner from the gamepad each frame.
    var analogLeftX: Int16 = 0
    var analogLeftY: Int16 = 0
    var analogRightX: Int16 = 0
    var analogRightY: Int16 = 0
    /// Touch pointer (DS bottom screen). Coordinates in libretro range, with
    /// `pointerPressed` gating whether the screen is being touched.
    var pointerX: Int16 = 0
    var pointerY: Int16 = 0
    var pointerPressed: Bool = false

    /// Forced core-option values (key → value), e.g. selecting a software
    /// renderer for N64. Returned to the core via the GET_VARIABLE callback.
    private let variableOverrides: [String: String]
    /// Heap C-string copies for the override values (the core keeps the pointer,
    /// so the storage must outlive it — owned here, freed in deinit). A Swift
    /// `[CChar]`'s buffer pointer is only valid inside `withUnsafeBufferPointer`,
    /// so it can't be handed out durably.
    private var variableCStrings: [String: UnsafeMutablePointer<CChar>] = [:]
    /// Reported once via GET_VARIABLE_UPDATE so the core picks up our overrides.
    private var variablesDirty = true

    /// Shared Vulkan context (`UnportedVkContext*`) for HW-render cores, or nil for
    /// software-only. When present and a core requests Vulkan, we share this
    /// device with it (stage-4 scaffolding; frame display is stage 5).
    private let vulkan: OpaquePointer?
    /// True once a core has accepted Vulkan HW rendering via SET_HW_RENDER.
    private var hwRenderActive = false

    /// Audio sink. The runner installs an AudioOutput that buffers samples and
    /// plays them through AVAudioEngine. Called from inside retro_run; the sink
    /// must be cheap (push into a ring buffer, no blocking).
    var audioSink: ((UnsafePointer<Int16>, Int) -> Void)?

    /// Frontend-visible system/save directories handed to the core via the
    /// environment callback. Cores look here for BIOS, system files, savedata.
    let systemDirectory: String
    let saveDirectory: String

    /// Heap C-string copies backing the directory pointers we hand to the core.
    /// libretro stores the pointer; the storage must outlive the core (freed in
    /// deinit).
    private let systemDirCString: UnsafeMutablePointer<CChar>
    private let saveDirCString: UnsafeMutablePointer<CChar>
    /// Heap copy of the loaded ROM's path. need_fullpath cores (e.g. PCSX-ReARMed)
    /// keep the `retro_game_info.path` pointer for the whole session and re-read
    /// the file lazily, so the string must stay valid until the core is gone.
    private var romPathCString: UnsafeMutablePointer<CChar>?

    // MARK: - Init / deinit

    /// Open a libretro core dylib. Returns nil if any required symbol is missing.
    /// `variableOverrides` forces specific core options (e.g. a software renderer).
    init?(dylib: URL, systemDirectory: URL, saveDirectory: URL,
          variableOverrides: [String: String] = [:],
          vulkan: OpaquePointer? = nil) {
        self.vulkan = vulkan
        guard let h = dlopen(dylib.path, RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }
        // Resolve every required symbol. If any is missing the dylib isn't a
        // libretro core (or is an older API rev) — bail out.
        func sym<T>(_ name: String, as: T.Type = T.self) -> T? {
            guard let p = dlsym(h, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard
            let f_init: @convention(c) () -> Void = sym("retro_init"),
            let f_deinit: @convention(c) () -> Void = sym("retro_deinit"),
            let f_setEnv: @convention(c) (@convention(c) (UInt32, UnsafeMutableRawPointer?) -> Bool) -> Void = sym("retro_set_environment"),
            let f_setVideo: @convention(c) (@convention(c) (UnsafeRawPointer?, UInt32, UInt32, Int) -> Void) -> Void = sym("retro_set_video_refresh"),
            let f_setAudio: @convention(c) (@convention(c) (Int16, Int16) -> Void) -> Void = sym("retro_set_audio_sample"),
            let f_setAudioBatch: @convention(c) (@convention(c) (UnsafePointer<Int16>?, Int) -> Int) -> Void = sym("retro_set_audio_sample_batch"),
            let f_setInputPoll: @convention(c) (@convention(c) () -> Void) -> Void = sym("retro_set_input_poll"),
            let f_setInputState: @convention(c) (@convention(c) (UInt32, UInt32, UInt32, UInt32) -> Int16) -> Void = sym("retro_set_input_state"),
            let f_loadGame: @convention(c) (UnsafeRawPointer?) -> Bool = sym("retro_load_game"),
            let f_unloadGame: @convention(c) () -> Void = sym("retro_unload_game"),
            let f_run: @convention(c) () -> Void = sym("retro_run"),
            let f_avInfo: @convention(c) (UnsafeMutableRawPointer?) -> Void = sym("retro_get_system_av_info"),
            let f_memData: @convention(c) (UInt32) -> UnsafeMutableRawPointer? = sym("retro_get_memory_data"),
            let f_memSize: @convention(c) (UInt32) -> Int = sym("retro_get_memory_size")
        else {
            dlclose(h)
            return nil
        }

        self.handle = h
        self.retro_init = f_init
        self.retro_deinit = f_deinit
        self.retro_set_environment = f_setEnv
        self.retro_set_video_refresh = f_setVideo
        self.retro_set_audio_sample = f_setAudio
        self.retro_set_audio_sample_batch = f_setAudioBatch
        self.retro_set_input_poll = f_setInputPoll
        self.retro_set_input_state = f_setInputState
        self.retro_load_game = f_loadGame
        self.retro_unload_game = f_unloadGame
        self.retro_run = f_run
        self.retro_get_system_av_info = f_avInfo
        self.retro_get_memory_data = f_memData
        self.retro_get_memory_size = f_memSize

        // Optional save-state entry points — resolved best-effort, not required.
        self.retro_serialize_size = sym("retro_serialize_size")
        self.retro_serialize = sym("retro_serialize")
        self.retro_unserialize = sym("retro_unserialize")

        try? FileManager.default.createDirectory(at: systemDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        self.systemDirectory = systemDirectory.path
        self.saveDirectory = saveDirectory.path
        self.systemDirCString = strdup(systemDirectory.path)
        self.saveDirCString = strdup(saveDirectory.path)

        self.variableOverrides = variableOverrides
        for (key, value) in variableOverrides {
            self.variableCStrings[key] = strdup(value)
        }
    }

    deinit {
        // retro_unload_game must have been called by the runner already.
        dlclose(handle)
        free(systemDirCString)
        free(saveDirCString)
        for (_, p) in variableCStrings { free(p) }
        free(romPathCString)
    }

    // MARK: - Lifecycle

    /// Bind the callbacks and call retro_init. Must be paired with shutdown().
    ///
    /// Order matters and follows RetroArch exactly: set_environment FIRST (the
    /// core registers options / HW-render needs during this), then retro_init,
    /// then the video/audio/input setters. Some cores (e.g. Mesen) allocate their
    /// emulator instance in retro_init and their setters write into it — calling
    /// retro_set_video_refresh before retro_init crashes them (EXC_BAD_ACCESS).
    func start() {
        LibretroCore.active = self
        retro_set_environment(cbEnvironment)
        retro_init()
        retro_set_video_refresh(cbVideoRefresh)
        retro_set_audio_sample(cbAudioSample)
        retro_set_audio_sample_batch(cbAudioSampleBatch)
        retro_set_input_poll(cbInputPoll)
        retro_set_input_state(cbInputState)
    }

    /// Load a ROM from disk. Returns false if the core rejects it.
    func loadGame(at path: URL) -> Bool {
        // Heap copy: the core may keep this pointer for the whole session
        // (need_fullpath cores re-open the file from it). Freed in deinit.
        free(romPathCString)
        romPathCString = strdup(path.path)
        var info = RetroGameInfo(path: romPathCString.map { UnsafePointer($0) },
                                 data: nil, size: 0, meta: nil)
        let ok = withUnsafePointer(to: &info) { p in
            retro_load_game(UnsafeRawPointer(p))
        }
        guard ok else { return false }
        // Pull AV info now that the game is loaded.
        var av = RetroSystemAVInfo(geometry: .init(base_width: 0, base_height: 0, max_width: 0, max_height: 0, aspect_ratio: 0),
                                   timing: .init(fps: 60, sample_rate: 32000))
        withUnsafeMutablePointer(to: &av) { p in
            retro_get_system_av_info(UnsafeMutableRawPointer(p))
        }
        fps = av.timing.fps
        sampleRate = av.timing.sample_rate
        baseWidth = Int(av.geometry.base_width)
        baseHeight = Int(av.geometry.base_height)
        // Signal the HW core that the shared context is ready to render into.
        if hwRenderActive, let vk = vulkan { unported_vk_invoke_context_reset(vk) }
        return true
    }

    /// One frame. The core synchronously invokes our video/audio/input callbacks
    /// during this call, then returns.
    func runFrame() {
        pendingFrame = nil
        LibretroCore.active = self
        retro_run()
    }

    /// Tear down the running game and the core, freeing all its state.
    func shutdown() {
        LibretroCore.active = self
        retro_unload_game()
        retro_deinit()
        if LibretroCore.active === self { LibretroCore.active = nil }
    }

    // MARK: - Callback dispatch

    /// libretro callbacks are plain C function pointers, so they can't capture
    /// `self`. We keep one "currently active" core and forward all callbacks to
    /// it. Set in start()/runFrame()/shutdown().
    fileprivate static weak var active: LibretroCore?

    /// True while some core is loaded and bound to the global callback slot. The
    /// frontend is single-core (callbacks forward to one `active`), so the runner
    /// uses this to refuse starting a second game while one is already running.
    static var isCoreActive: Bool { active != nil }

    fileprivate func handleEnvironment(cmd: UInt32, data: UnsafeMutableRawPointer?) -> Bool {
        switch cmd {
        case LibretroEnv.SET_PIXEL_FORMAT:
            guard let p = data?.assumingMemoryBound(to: Int32.self) else { return false }
            if let fmt = LibretroPixelFormat(rawValue: p.pointee) {
                pixelFormat = fmt
                return true
            }
            return false
        case LibretroEnv.GET_SYSTEM_DIRECTORY:
            // The core gets a pointer to our heap C-string; we own the storage.
            guard let dst = data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self) else { return false }
            dst.pointee = UnsafePointer(systemDirCString)
            return true
        case LibretroEnv.GET_SAVE_DIRECTORY:
            guard let dst = data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self) else { return false }
            dst.pointee = UnsafePointer(saveDirCString)
            return true
        case LibretroEnv.SET_SUPPORT_NO_GAME:
            return true
        case LibretroEnv.GET_VARIABLE:
            // The core asks for an option value; answer only the keys we override.
            guard let data else { return false }
            let v = data.assumingMemoryBound(to: RetroVariable.self)
            guard let keyPtr = v.pointee.key else { return false }
            let key = String(cString: keyPtr)
            guard let cstr = variableCStrings[key] else { return false }
            v.pointee.value = UnsafePointer(cstr)   // heap storage owned by self
            return true
        case LibretroEnv.SET_VARIABLES:
            // The core advertises its options; we don't surface a UI, we just
            // override specific keys via GET_VARIABLE. Accept and move on.
            return true
        case LibretroEnv.GET_VARIABLE_UPDATE:
            // Signal "options changed" exactly once so the core re-reads them.
            if let data {
                data.assumingMemoryBound(to: Bool.self).pointee = variablesDirty
            }
            variablesDirty = false
            return true
        case LibretroEnv.SET_HW_RENDER:
            // Accept only Vulkan, and only when a shared Vulkan context was provided.
            guard let data, let vk = vulkan else {
                NSLog("LibretroCore: SET_HW_RENDER refused (no Vulkan context; a software core is required).")
                return false
            }
            if unported_vk_accept_hw_render(vk, data) != 0 {
                hwRenderActive = true
                return true
            }
            NSLog("LibretroCore: SET_HW_RENDER refused (non-Vulkan HW context, not supported).")
            return false
        case LibretroEnv.SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE:
            // The core offers to create the VkDevice with the features it needs.
            guard let data, let vk = vulkan else { return false }
            return unported_vk_negotiate(vk, data) != 0
        case LibretroEnv.GET_HW_RENDER_INTERFACE:
            // Hand the core our retro_hw_render_interface_vulkan (our device + callbacks).
            guard let data, let vk = vulkan, hwRenderActive else { return false }
            data.assumingMemoryBound(to: UnsafeRawPointer?.self).pointee = unported_vk_render_interface(vk)
            return true
        default:
            // Plenty of commands we don't implement yet — returning false is
            // the documented "not supported" response and most cores cope.
            return false
        }
    }

    fileprivate func handleVideoRefresh(data: UnsafeRawPointer?, width: UInt32, height: UInt32, pitch: Int) {
        // RETRO_HW_FRAME_BUFFER_VALID ((void*)-1): the frame is in the shared
        // VkImage (set via the HW interface), not CPU memory. Displaying it is
        // stage 5; for now we don't produce a CPU frame for HW-rendered cores.
        if UInt(bitPattern: data) == UInt.max { return }
        guard let data, width > 0, height > 0 else { return }
        let w = Int(width), h = Int(height)
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        switch pixelFormat {
        case .xrgb8888:
            // Source is 32-bit ARGB little-endian → reorder to BGRA per row.
            let src = data.assumingMemoryBound(to: UInt32.self)
            let srcRowStride = pitch / 4
            for y in 0..<h {
                for x in 0..<w {
                    let px = src[y * srcRowStride + x]
                    let b = UInt8(px & 0xFF)
                    let g = UInt8((px >> 8) & 0xFF)
                    let r = UInt8((px >> 16) & 0xFF)
                    let o = (y * w + x) * 4
                    bgra[o + 0] = b
                    bgra[o + 1] = g
                    bgra[o + 2] = r
                    bgra[o + 3] = 255
                }
            }
        case .rgb565:
            let src = data.assumingMemoryBound(to: UInt16.self)
            let srcRowStride = pitch / 2
            for y in 0..<h {
                for x in 0..<w {
                    let px = src[y * srcRowStride + x]
                    let r5 = UInt32((px >> 11) & 0x1F)
                    let g6 = UInt32((px >> 5) & 0x3F)
                    let b5 = UInt32(px & 0x1F)
                    let r = UInt8((r5 * 255 + 15) / 31)
                    let g = UInt8((g6 * 255 + 31) / 63)
                    let b = UInt8((b5 * 255 + 15) / 31)
                    let o = (y * w + x) * 4
                    bgra[o + 0] = b
                    bgra[o + 1] = g
                    bgra[o + 2] = r
                    bgra[o + 3] = 255
                }
            }
        case .xrgb1555:
            let src = data.assumingMemoryBound(to: UInt16.self)
            let srcRowStride = pitch / 2
            for y in 0..<h {
                for x in 0..<w {
                    let px = src[y * srcRowStride + x]
                    let r5 = UInt32((px >> 10) & 0x1F)
                    let g5 = UInt32((px >> 5) & 0x1F)
                    let b5 = UInt32(px & 0x1F)
                    let r = UInt8((r5 * 255 + 15) / 31)
                    let g = UInt8((g5 * 255 + 15) / 31)
                    let b = UInt8((b5 * 255 + 15) / 31)
                    let o = (y * w + x) * 4
                    bgra[o + 0] = b
                    bgra[o + 1] = g
                    bgra[o + 2] = r
                    bgra[o + 3] = 255
                }
            }
        }
        pendingFrame = LibretroVideoFrame(width: w, height: h, bgraBytes: bgra)
    }

    fileprivate func handleInputState(port: UInt32, device: UInt32, index: UInt32, id: UInt32) -> Int16 {
        guard port == 0 else { return 0 }
        switch device {
        case RETRO_DEVICE_JOYPAD:
            return (joypad & (1 << id)) != 0 ? 1 : 0
        case RETRO_DEVICE_ANALOG:
            switch (index, id) {
            case (RETRO_DEVICE_INDEX_ANALOG_LEFT,  RETRO_DEVICE_ID_ANALOG_X): return analogLeftX
            case (RETRO_DEVICE_INDEX_ANALOG_LEFT,  RETRO_DEVICE_ID_ANALOG_Y): return analogLeftY
            case (RETRO_DEVICE_INDEX_ANALOG_RIGHT, RETRO_DEVICE_ID_ANALOG_X): return analogRightX
            case (RETRO_DEVICE_INDEX_ANALOG_RIGHT, RETRO_DEVICE_ID_ANALOG_Y): return analogRightY
            default: return 0
            }
        case RETRO_DEVICE_POINTER:
            switch id {
            case RETRO_DEVICE_ID_POINTER_X:       return pointerX
            case RETRO_DEVICE_ID_POINTER_Y:       return pointerY
            case RETRO_DEVICE_ID_POINTER_PRESSED: return pointerPressed ? 1 : 0
            default: return 0
            }
        default:
            return 0
        }
    }

    fileprivate func handleAudioBatch(data: UnsafePointer<Int16>?, frames: Int) -> Int {
        if let data, frames > 0, let sink = audioSink { sink(data, frames) }
        return frames
    }

    fileprivate func handleAudioSample(left: Int16, right: Int16) {
        guard let sink = audioSink else { return }
        var pair: (Int16, Int16) = (left, right)
        withUnsafePointer(to: &pair) { ptr in
            ptr.withMemoryRebound(to: Int16.self, capacity: 2) { p in
                sink(p, 1)
            }
        }
    }

    // MARK: - Save RAM (battery-backed cartridge memory)
    //
    // Libretro exposes the SRAM as a pointer + size on the core's memory map
    // (RETRO_MEMORY_SAVE_RAM = 0). The buffer is owned by the core and lives
    // for the duration of the loaded game; we copy bytes in/out around start
    // and stop to persist save files between sessions.

    /// Snapshot of the SRAM (e.g. for writing to disk). Empty if the core has
    /// no battery memory for the loaded game.
    func saveRAMSnapshot() -> Data {
        let size = retro_get_memory_size(0)
        guard size > 0, let ptr = retro_get_memory_data(0) else { return Data() }
        return Data(bytes: ptr, count: size)
    }

    /// Overwrite the core's SRAM from a previously-saved snapshot. Sizes
    /// must match; mismatched files are silently ignored (the game just
    /// starts fresh).
    func restoreSaveRAM(_ data: Data) {
        let size = retro_get_memory_size(0)
        guard size > 0, data.count == size, let ptr = retro_get_memory_data(0) else { return }
        data.withUnsafeBytes { raw in
            if let src = raw.baseAddress {
                memcpy(ptr, src, size)
            }
        }
    }

    // MARK: - Save-states (full machine snapshot)
    //
    // retro_serialize captures the *entire* emulated machine (CPU, RAM, video
    // and audio state), unlike SRAM which is just battery memory. Lets the user
    // snapshot and restore mid-frame. The buffer size can change as the game
    // runs, so we always query retro_serialize_size right before serializing.

    /// True if the loaded core supports save-states.
    var supportsSaveStates: Bool { retro_serialize_size != nil && retro_serialize != nil }

    /// Snapshot the full machine state, or nil if the core doesn't support it.
    func saveState() -> Data? {
        LibretroCore.active = self
        guard let sizeFn = retro_serialize_size, let serFn = retro_serialize else { return nil }
        let size = sizeFn()
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return serFn(base, size)
        }
        return ok ? data : nil
    }

    /// Restore a previously-saved machine state. Returns false if unsupported,
    /// the data is empty, or the core rejects it (e.g. saved by a different
    /// core version).
    func loadState(_ data: Data) -> Bool {
        LibretroCore.active = self
        guard let unserFn = retro_unserialize, !data.isEmpty else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return unserFn(base, data.count)
        }
    }
}

// MARK: - Free-function C callbacks (forward to LibretroCore.active)

private func cbEnvironment(cmd: UInt32, data: UnsafeMutableRawPointer?) -> Bool {
    LibretroCore.active?.handleEnvironment(cmd: cmd, data: data) ?? false
}

private func cbVideoRefresh(data: UnsafeRawPointer?, width: UInt32, height: UInt32, pitch: Int) {
    LibretroCore.active?.handleVideoRefresh(data: data, width: width, height: height, pitch: pitch)
}

private func cbAudioSample(left: Int16, right: Int16) {
    LibretroCore.active?.handleAudioSample(left: left, right: right)
}

private func cbAudioSampleBatch(data: UnsafePointer<Int16>?, frames: Int) -> Int {
    LibretroCore.active?.handleAudioBatch(data: data, frames: frames) ?? frames
}

private func cbInputPoll() { /* the runner refreshes `joypad` from outside */ }

private func cbInputState(port: UInt32, device: UInt32, index: UInt32, id: UInt32) -> Int16 {
    LibretroCore.active?.handleInputState(port: port, device: device, index: index, id: id) ?? 0
}
