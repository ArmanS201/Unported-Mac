// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// The two ways the library's "+" adds something (toolbar button and grid tile):
/// add a file as it is (drag or pick), or run a Windows installer first. Same two
/// entries as File ▸ Add App (⌘O) and Install Windows App (⇧⌘O).
/// In Tools the "+" adds an extension and shows no menu.
struct AddMenuItems: View {
    let onAddFile: () -> Void
    let onInstall: () -> Void

    var body: some View {
        Button(AddChoice.addFile.title, systemImage: AddChoice.addFile.symbol, action: onAddFile)
        Button(AddChoice.install.title, systemImage: AddChoice.install.symbol, action: onInstall)
    }
}

enum AddChoice {
    case addFile, install

    var title: String {
        switch self {
        case .addFile: String(localized: "Add a File…")
        case .install: String(localized: "Install Windows App…")
        }
    }

    var symbol: String {
        switch self {
        case .addFile: "doc.badge.plus"
        case .install: "arrow.down.app"
        }
    }

    /// Pops the same two entries up under the pointer, for a "+" drawn as a custom
    /// view (the grid tile): a SwiftUI `Menu` label on macOS keeps only a title and an
    /// icon, so the tile itself can't be one.
    @MainActor
    static func popUp(onAddFile: @escaping () -> Void, onInstall: @escaping () -> Void) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(.addFile, onAddFile))
        menu.addItem(ClosureMenuItem(.install, onInstall))
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// An `NSMenuItem` that runs a closure (NSMenu only knows target/action).
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ choice: AddChoice, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: choice.title, action: #selector(fire), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}
