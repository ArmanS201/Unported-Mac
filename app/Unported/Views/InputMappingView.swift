// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import GameController

/// Per-system controls: rebind keyboard and gamepad for each emulated core.
/// Pick a system, then click a binding and press the key / controller button to
/// assign it. Saved per core in InputMappingStore.
struct InputMappingView: View {
    @State private var coreID = EmulatorCoreManager.allCores.first?.id ?? ""
    @State private var mapping = InputMapping.default
    @State private var capture: Capture?
    @State private var capturer = GamepadCapture()

    /// What we're currently waiting to rebind.
    private enum Capture: Equatable {
        case keyboard(PadButton)
        case gamepad(PadButton)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                systemPicker
                bindingsTable
                resetButton
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .overlay { keyboardCaptureOverlay }
        .onAppear { reload() }
        .onChange(of: coreID) { _, _ in reload() }
        .onDisappear { capturer.clear() }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Settings")
                .font(.system(size: 11, weight: .semibold)).tracking(0.6).textCase(.uppercase)
                .foregroundStyle(Theme.accent)
            Text("Controls")
                .font(.system(size: 28, weight: .semibold)).tracking(-0.5)
                .foregroundStyle(Theme.textPrimary)
            Text("Customize the keyboard and controller for each emulated system.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var systemPicker: some View {
        HStack(spacing: 12) {
            Picker("System", selection: $coreID) {
                ForEach(EmulatorCoreManager.allCores) { core in
                    Text(core.displayName).tag(core.id)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            if InputMappingStore.shared.isCustomised(coreID) {
                Text("Custom").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
            }
            Spacer()
        }
    }

    private var bindingsTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Button").frame(width: 120, alignment: .leading)
                Text("Keyboard").frame(maxWidth: .infinity, alignment: .leading)
                Text("Controller").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 14).padding(.bottom, 8)

            ForEach(PadButton.allCases) { button in
                HStack {
                    Text(button.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 120, alignment: .leading)
                    bindingChip(title: keyboardLabel(button),
                                active: capture == .keyboard(button)) {
                        capture = .keyboard(button)
                        capturer.clear()
                    }
                    bindingChip(title: gamepadLabel(button),
                                active: capture == .gamepad(button)) {
                        beginGamepadCapture(for: button)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(PadButton.allCases.firstIndex(of: button)! % 2 == 0
                            ? Color.clear : Theme.separator.opacity(0.25))
            }
        }
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(.quaternary.opacity(0.4)))
    }

    private func bindingChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(active ? String(localized: "Press…") : title)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(active ? Theme.accent : Theme.textPrimary)
                Spacer(minLength: 0)
                if !active {
                    Image(systemName: "pencil")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(active ? Theme.accent.opacity(0.12) : Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(active ? Theme.accent : Theme.separator, lineWidth: active ? 1 : 0.6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .help("Click, then press the key or button to assign")
    }

    private var resetButton: some View {
        HStack {
            Spacer()
            if capture != nil {
                Button("Cancel Capture") { capture = nil; capturer.clear() }
                    .buttonStyle(.borderless).tint(Theme.textSecondary)
            }
            Button("Reset This System", systemImage: "arrow.counterclockwise") {
                InputMappingStore.shared.reset(coreID)
                mapping = .default
                capture = nil; capturer.clear()
            }
            .buttonStyle(.bordered)
        }
    }

    /// Full-pane overlay shown while waiting on a keyboard rebind. Carries a
    /// real, sized KeyCaptureView so it reliably becomes first responder and
    /// receives the keystroke (a 0×0 detached node often never does). Esc
    /// cancels without binding.
    @ViewBuilder
    private var keyboardCaptureOverlay: some View {
        if case .keyboard(let button) = capture {
            ZStack {
                KeyCaptureView { keyCode in
                    if keyCode == 53 { capture = nil; return }   // Esc → cancel
                    mapping.setKey(Int(keyCode), for: button)
                    persist()
                    capture = nil
                }
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 8) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 28)).foregroundStyle(.white)
                    Text("Press a key for “\(button.label)”")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("Esc to cancel")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                }
                .padding(28)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { capture = nil }
        }
    }

    // MARK: Labels

    private func keyboardLabel(_ button: PadButton) -> String {
        guard let code = mapping.keyCode(for: button) else { return "–" }
        return Self.keyName(code)
    }
    private func gamepadLabel(_ button: PadButton) -> String {
        mapping.gamepadInput(for: button)?.label ?? "–"
    }

    // MARK: Actions

    private func reload() {
        mapping = InputMappingStore.shared.mapping(for: coreID)
        capture = nil
        capturer.clear()
    }

    private func persist() {
        InputMappingStore.shared.update(mapping, for: coreID)
    }

    private func beginGamepadCapture(for button: PadButton) {
        capture = .gamepad(button)
        capturer.begin { input in
            mapping.setGamepad(input, for: button)
            persist()
            capture = nil
        }
    }

    /// Human-readable name for a macOS virtual key code (common keys only).
    static func keyName(_ code: Int) -> String {
        if let name = keyNames[code] { return name }
        return String(localized: "Key \(code)")
    }
    private static let keyNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
        36: String(localized: "⏎ Return"), 48: "⇥ Tab", 49: String(localized: "Space"), 51: "⌫", 53: String(localized: "Esc"),
        123: String(localized: "← Left"), 124: String(localized: "→ Right"), 125: String(localized: "↓ Down"), 126: String(localized: "↑ Up"),
        56: String(localized: "⇧ Shift"), 60: String(localized: "⇧ Right Shift"), 58: "⌥ Option", 55: "⌘ Cmd", 59: "⌃ Ctrl",
    ]
}

// MARK: - Gamepad capture helper

/// Waits for the next controller button press across all connected gamepads and
/// reports which input it was, then detaches itself.
@MainActor
final class GamepadCapture {
    private var active = false

    func begin(_ onCapture: @escaping (GamepadInput) -> Void) {
        active = true
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = { [weak self] pad, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.active,
                          let input = GamepadInput.firstPressed(on: pad) else { return }
                    self.active = false
                    self.clear()
                    onCapture(input)
                }
            }
        }
    }

    func clear() {
        active = false
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
        }
    }
}

// MARK: - Keyboard capture (first-responder NSView)

private struct KeyCaptureView: NSViewRepresentable {
    let onKey: (UInt16) -> Void

    func makeNSView(context: Context) -> CaptureNSView {
        let v = CaptureNSView()
        v.onKey = onKey
        return v
    }
    func updateNSView(_ nsView: CaptureNSView, context: Context) { nsView.onKey = onKey }

    final class CaptureNSView: NSView {
        var onKey: ((UInt16) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
        override func keyDown(with event: NSEvent) { onKey?(event.keyCode) }
    }
}
