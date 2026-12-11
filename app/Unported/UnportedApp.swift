// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Identifier for an emulator window. We can't pass URLs directly through a
/// `WindowGroup(for:)` because they're not `Codable`, so we ferry the ROM path
/// and the core id as a small Hashable struct. `appID` (optional) is the library
/// entry's id so the emulator window can report back the running state; nil when
/// opened from outside the library.
struct EmulatorLaunch: Hashable, Codable {
    let romPath: String
    let coreID: String
    var appID: UUID? = nil
}

/// Removes AppKit's auto-inserted "Format" menu (Font / Text / bold-italic-underline),
/// which SwiftUI adds because the app has text fields but which is irrelevant here:
/// `CommandGroup(replacing: .textFormatting)` only empties its items, it doesn't drop
/// the menu container, so we strip it from the main menu at the AppKit level.
final class UnportedAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        removeFormatMenu()
        _ = AppUpdater.shared   // starts Sparkle: daily background check for a new version
    }

    /// Double-clicking a `.unportedext` in the Finder lands here.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == ExtensionManifest.fileExtension {
            MainActor.assumeIsolated { ExtensionManager.shared.requestInstall(url) }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { removeFormatMenu() }
    // SwiftUI re-inserts the Format menu whenever the menu is rebuilt (e.g. when the
    // speedrun bubble becomes key), and the exact timing is racy. `applicationDidUpdate`
    // fires on every run-loop pass, so removing here (a guarded, ~8-item scan when the
    // menu is absent) keeps Format gone for good without flicker.
    func applicationDidUpdate(_ notification: Notification) { removeFormatMenu() }

    private func removeFormatMenu() {
        guard let main = NSApp.mainMenu,
              let item = main.items.first(where: { $0.title == "Format" || $0.submenu?.title == "Format" })
        else { return }
        main.removeItem(item)
    }
}

@main
struct UnportedApp: App {
    @NSApplicationDelegateAdaptor(UnportedAppDelegate.self) private var appDelegate
    @State private var library = AppLibrary()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .frame(minWidth: 900, minHeight: 600)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1040, height: 720)
        .commands { UnportedCommands(library: library) }

        // Per-game emulator window. Opened from the library tile via
        // `openWindow(id: "emulator", value: EmulatorLaunch(...))`.
        WindowGroup(id: "emulator", for: EmulatorLaunch.self) { $launch in
            if let launch,
               let spec = EmulatorCoreManager.allCores.first(where: { $0.id == launch.coreID }) {
                EmulatorPlayerView(rom: URL(fileURLWithPath: launch.romPath), core: spec,
                                   appID: launch.appID)
                    .environment(library)
            } else {
                Text("Invalid launch.").padding()
            }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 720, height: 480)

        // Speedrun stopwatch: a small utility window kept at the floating level so
        // it stays visible above game windows (Wine games run in their own windows,
        // outside Unported). One chrono per game (each with its own PB/golds records),
        // plus the generic one, opened from the Tools tile or a game tile's
        // context menu. A nil launch value (plain window restore) falls back to
        // the generic chrono.
        WindowGroup(id: "speedrun", for: SpeedrunLaunch.self) { $launch in
            SpeedrunTimerView(launch: launch ?? .general)
                .containerBackground(.clear, for: .window)   // transparent → only the glass bubble shows
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowLevel(.floating)
        .defaultPosition(.topTrailing)

        // In-app help book, opened from the Help menu (⌘?): replaces macOS's default
        // "Help isn't available for Unported".
        Window("Unported Help", id: "unported-help") {
            HelpView()
        }
        .defaultSize(width: 620, height: 640)
    }
}

struct RootView: View {
    @Environment(AppLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if library.isConfigured {
                LibraryView()
            } else {
                WelcomeView()
            }
        }
        .background(AppBackground())
        // The Help menu command posts this; opening the window needs a view's
        // `openWindow` environment, and RootView is always present (Welcome or library).
        .onReceive(NotificationCenter.default.publisher(for: .unportedShowHelp)) { _ in
            openWindow(id: "unported-help")
        }
        .onReceive(NotificationCenter.default.publisher(for: .unportedShowSpeedrun)) { _ in
            openWindow(id: "speedrun", value: SpeedrunLaunch.general)
        }
    }
}
