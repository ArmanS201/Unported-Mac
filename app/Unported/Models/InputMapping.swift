// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GameController
import Observation

/// A logical console button the player can bind. Maps onto a libretro joypad bit.
enum PadButton: String, CaseIterable, Codable, Identifiable {
    case up, down, left, right, a, b, x, y, l, r, l2, r2, l3, r3, start, select
    var id: String { rawValue }

    /// The RETRO_DEVICE_ID_JOYPAD_* index this button drives.
    var libretroBit: UInt32 {
        switch self {
        case .b:      LibretroButton.b
        case .y:      LibretroButton.y
        case .select: LibretroButton.select
        case .start:  LibretroButton.start
        case .up:     LibretroButton.up
        case .down:   LibretroButton.down
        case .left:   LibretroButton.left
        case .right:  LibretroButton.right
        case .a:      LibretroButton.a
        case .x:      LibretroButton.x
        case .l:      LibretroButton.l
        case .r:      LibretroButton.r
        case .l2:     LibretroButton.l2
        case .r2:     LibretroButton.r2
        case .l3:     LibretroButton.l3
        case .r3:     LibretroButton.r3
        }
    }

    var label: String {
        switch self {
        case .up: String(localized: "Up");  case .down: String(localized: "Down");   case .left: String(localized: "Left"); case .right: String(localized: "Right")
        case .a: "A";      case .b: "B";        case .x: "X";         case .y: "Y"
        case .l: "L";      case .r: "R";        case .l2: "L2 (Z N64)"; case .r2: "R2"
        case .l3: "L3";    case .r3: "R3";      case .start: "Start"; case .select: "Select"
        }
    }
}

/// A physical input on a modern game controller (the subset we bind).
enum GamepadInput: String, CaseIterable, Codable, Identifiable {
    case a, b, x, y, l1, r1, l2, r2, l3, r3, options, menu, up, down, left, right
    var id: String { rawValue }

    var label: String {
        switch self {
        case .a: "A";  case .b: "B";  case .x: "X";  case .y: "Y"
        case .l1: "L1"; case .r1: "R1"; case .l2: "L2"; case .r2: "R2"
        case .l3: String(localized: "L3 (left stick click)"); case .r3: String(localized: "R3 (right stick click)")
        case .options: "Options"; case .menu: "Menu"
        case .up: "D-pad ↑"; case .down: "D-pad ↓"; case .left: "D-pad ←"; case .right: "D-pad →"
        }
    }

    /// The concrete button on a connected extended gamepad, if present.
    func button(on pad: GCExtendedGamepad) -> GCControllerButtonInput? {
        switch self {
        case .a:       pad.buttonA
        case .b:       pad.buttonB
        case .x:       pad.buttonX
        case .y:       pad.buttonY
        case .l1:      pad.leftShoulder
        case .r1:      pad.rightShoulder
        case .l2:      pad.leftTrigger
        case .r2:      pad.rightTrigger
        case .l3:      pad.leftThumbstickButton
        case .r3:      pad.rightThumbstickButton
        case .options: pad.buttonOptions
        case .menu:    pad.buttonMenu
        case .up:      pad.dpad.up
        case .down:    pad.dpad.down
        case .left:    pad.dpad.left
        case .right:   pad.dpad.right
        }
    }

    /// The first input currently held on `pad` — used to capture a rebind.
    static func firstPressed(on pad: GCExtendedGamepad) -> GamepadInput? {
        allCases.first { $0.button(on: pad)?.isPressed == true }
    }
}

/// Which macOS key and which controller input drive each console button. Stored
/// per core (one mapping per emulated system).
struct InputMapping: Codable, Equatable {
    /// PadButton.rawValue → macOS key code.
    var keyboard: [String: Int]
    /// PadButton.rawValue → GamepadInput.rawValue.
    var gamepad: [String: String]

    func keyCode(for button: PadButton) -> Int? { keyboard[button.rawValue] }
    func gamepadInput(for button: PadButton) -> GamepadInput? {
        gamepad[button.rawValue].flatMap(GamepadInput.init(rawValue:))
    }

    mutating func setKey(_ code: Int, for button: PadButton) { keyboard[button.rawValue] = code }
    mutating func setGamepad(_ input: GamepadInput, for button: PadButton) {
        gamepad[button.rawValue] = input.rawValue
    }

    /// The factory mapping (matches the historical hardcoded controls):
    /// Z/X = B/A, A/S = Y/X, Q/W = L/R, arrows = D-pad, Return = Start, Space = Select.
    static let `default` = InputMapping(
        keyboard: [
            "up": 126, "down": 125, "left": 123, "right": 124,
            "b": 6, "a": 7, "y": 0, "x": 1,            // Z X A S
            "l": 12, "r": 13,                          // Q W
            "l2": 14, "r2": 15,                        // E R  (N64 Z trigger = L2)
            "start": 36, "select": 49,                 // Return Space
        ],
        gamepad: [
            // Nintendo physical layout → libretro: A↔B and X↔Y are swapped.
            "b": "a", "a": "b", "y": "x", "x": "y",
            "l": "l1", "r": "r1", "l2": "l2", "r2": "r2", "l3": "l3", "r3": "r3",
            "select": "options", "start": "menu",
            "up": "up", "down": "down", "left": "left", "right": "right",
        ])
}

/// Persists one InputMapping per core id. Falls back to `InputMapping.default`
/// for cores the user hasn't customised.
@MainActor
@Observable
final class InputMappingStore {
    static let shared = InputMappingStore()

    private var perCore: [String: InputMapping] = [:]

    private static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported/input_mappings.json", isDirectory: false)
    }

    init() {
        if let data = try? Data(contentsOf: Self.storeURL),
           let decoded = try? JSONDecoder().decode([String: InputMapping].self, from: data) {
            perCore = decoded
        }
    }

    func mapping(for coreID: String) -> InputMapping { perCore[coreID] ?? .default }
    func isCustomised(_ coreID: String) -> Bool { perCore[coreID] != nil }

    func update(_ mapping: InputMapping, for coreID: String) {
        perCore[coreID] = mapping
        save()
    }

    func reset(_ coreID: String) {
        perCore.removeValue(forKey: coreID)
        save()
    }

    private func save() {
        let dir = Self.storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(perCore) {
            try? data.write(to: Self.storeURL, options: .atomic)
        }
    }
}
