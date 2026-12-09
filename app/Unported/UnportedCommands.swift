// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Menu-bar commands posted to the running `LibraryView`. The view captures only a
/// snapshot of its state, so menu actions can't mutate it directly — they post a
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
///   • Unported ▸ Réglages… (⌘,) jumps to the Système page (standard Settings slot).
///   • Fichier: Ajouter une app (⌘O), Installer une app Windows (⇧⌘O), Chrono Speedrun (⌘T).
///   • Bibliothèque: navigation to every section (⌘1–⌘7 for the library views).
///   • Aide ▸ Aide Unported (⌘?) opens the in-app help book.
///   • Print + rich-text formatting groups are removed (neither applies); Édition's
///     undo/copy/paste/select-all is kept — the app has real text fields.
/// Actions that mutate the library or open windows post notifications the running
/// views observe; section/window items are disabled until the engine is configured.
struct UnportedCommands: Commands {
    var library: AppLibrary

    private var ready: Bool { library.isConfigured }

    var body: some Commands {
        // App menu: a real Settings entry (⌘,) pointing at the Système page.
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") { go(.updates) }
                .keyboardShortcut(",")
                .disabled(!ready)
        }

        // Fichier.
        CommandGroup(replacing: .newItem) {
            Button("Ajouter une app…") { post(.unportedAddApp) }
                .keyboardShortcut("o")
                .disabled(!ready)
            Button("Installer une app Windows…") { post(.unportedInstallApp) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!ready)
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Chrono Speedrun") { post(.unportedShowSpeedrun) }
                .keyboardShortcut("t")
        }

        // Strip the inapplicable default groups.
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .textFormatting) {}

        // Aide: a real in-app help book (replaces "Aucune aide disponible").
        CommandGroup(replacing: .help) {
            Button("Aide Unported") { post(.unportedShowHelp) }
                .keyboardShortcut("?")
        }

        // Navigation.
        CommandMenu("Bibliothèque") {
            nav("Toutes les apps", .all, key: "1")
            nav("En cours", .running, key: "2")
            nav("Récentes", .recent, key: "3")
            Divider()
            nav("PC", .pc, key: "4")
            nav("Switch", .switchGames, key: "5")
            nav("Rétro", .retro, key: "6")
            nav("Outils", .tools, key: "7")
            Divider()
            nav("Steam", .steam)
            nav("Astris", .astris)
            Divider()
            nav("Contrôles", .controls)
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    private func go(_ section: LibrarySection) {
        NotificationCenter.default.post(name: .unportedGoToSection, object: section)
    }

    @ViewBuilder
    private func nav(_ title: String, _ section: LibrarySection, key: KeyEquivalent? = nil) -> some View {
        let button = Button(title) { go(section) }.disabled(!ready)
        if let key { button.keyboardShortcut(key) } else { button }
    }
}
