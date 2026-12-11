// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Menu-bar commands posted to the running `LibraryView`. The view captures only a
/// snapshot of its state, so menu actions can't mutate it directly: they post a
/// notification the view observes via `.onReceive`.
extension Notification.Name {
    static let unportedAddApp = Notification.Name("unported.addApp")
    static let unportedInstallApp = Notification.Name("unported.installApp")
    static let unportedGoToSection = Notification.Name("unported.goToSection")
    static let unportedShowHelp = Notification.Name("unported.showHelp")
    static let unportedShowSpeedrun = Notification.Name("unported.showSpeedrun")
}

/// Unported-specific menu bar, tailored to the app rather than the generic document-app
/// defaults SwiftUI ships:
///   • Unported ▸ Check for Updates… asks Sparkle for a new version of the app.
///   • Unported ▸ Settings… (⌘,) jumps to the System page (standard Settings slot).
///   • File: Add App (⌘O), Install Windows App (⇧⌘O), Speedrun Timer (⌘T).
///   • Library: navigation to every section (⌘1–⌘7 for the library views).
///   • Help ▸ Unported Help (⌘?) opens the in-app help book.
///   • Print + rich-text formatting groups are removed (neither applies); Edit's
///     undo/copy/paste/select-all is kept: the app has real text fields.
/// Actions that mutate the library or open windows post notifications the running
/// views observe; section/window items are disabled until the engine is configured.
struct UnportedCommands: Commands {
    var library: AppLibrary

    private var ready: Bool { library.isConfigured }

    var body: some Commands {
        // App menu: Check for Updates (Sparkle), right under About.
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { AppUpdater.shared.checkForUpdates() }
                .disabled(!AppUpdater.shared.canCheckForUpdates)
        }

        // App menu: a real Settings entry (⌘,) pointing at the System page.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { go(.updates) }
                .keyboardShortcut(",")
                .disabled(!ready)
        }

        // File.
        CommandGroup(replacing: .newItem) {
            Button("Add App…") { post(.unportedAddApp) }
                .keyboardShortcut("o")
                .disabled(!ready)
            Button("Install Windows App…") { post(.unportedInstallApp) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!ready)
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Speedrun Timer") { post(.unportedShowSpeedrun) }
                .keyboardShortcut("t")
        }

        // Strip the inapplicable default groups.
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .textFormatting) {}

        // Help: a real in-app help book (replaces "No help available").
        CommandGroup(replacing: .help) {
            Button("Unported Help") { post(.unportedShowHelp) }
                .keyboardShortcut("?")
        }

        // Navigation.
        CommandMenu("Library") {
            nav("All Apps", .all, key: "1")
            nav("Running", .running, key: "2")
            nav("Recent", .recent, key: "3")
            Divider()
            nav("PC", .pc, key: "4")
            nav("Switch", .switchGames, key: "5")
            nav("Retro", .retro, key: "6")
            nav("Tools", .tools, key: "7")
            Divider()
            nav("Steam", .steam)
            nav("Astris", .astris)
            Divider()
            nav("Controls", .controls)
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    private func go(_ section: LibrarySection) {
        NotificationCenter.default.post(name: .unportedGoToSection, object: section)
    }

    @ViewBuilder
    private func nav(_ title: LocalizedStringKey, _ section: LibrarySection, key: KeyEquivalent? = nil) -> some View {
        let button = Button(title) { go(section) }.disabled(!ready)
        if let key { button.keyboardShortcut(key) } else { button }
    }
}
