// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Observation

/// The app's single source of truth: the configured GPTK environment plus the
/// library of added Windows apps. Persisted as JSON in Application Support.
@MainActor
@Observable
final class AppLibrary {
    var environment: EngineEnvironment?
    var apps: [WindowsApp] = []
    /// IDs of apps currently running (tracked by WineRunner).
    var running: Set<UUID> = []
    /// Last-launched date per Steam appID. Steam games are transient (re-scanned,
    /// never stored in `apps`), so their "recently used" timestamp can't live on the
    /// tile: we persist it here and stamp it back onto the tiles each scan, so they
    /// show up in the "Recent" section like manually-added apps do.
    var steamLastUsed: [String: Date] = [:]

    var isConfigured: Bool { environment?.isValid == true }

    // MARK: Persistence

    private struct Persisted: Codable {
        var environment: EngineEnvironment?
        var apps: [WindowsApp]
        /// Optional so libraries saved before this field decode cleanly.
        var steamLastUsed: [String: Date]? = nil
    }

    private static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported", isDirectory: true)
    }
    private static var storeURL: URL { supportDir.appendingPathComponent("library.json") }

    /// Wine prefixes live here, one folder per app.
    static var prefixesDir: URL { supportDir.appendingPathComponent("Prefixes", isDirectory: true) }

    /// Unported's own copies of the logos chosen by the user.
    private static var logosDir: URL { supportDir.appendingPathComponent("Logos", isDirectory: true) }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: Self.storeURL),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        environment = decoded.environment
        apps = decoded.apps
        steamLastUsed = decoded.steamLastUsed ?? [:]
        keepChosenLogos()

        // If the persisted environment points at the app-managed Engine but the
        // installed binary isn't the pinned version (e.g. the user migrated their
        // ~/Library/Application Support/Unported folder from another Mac that had an
        // older Wine), drop it: RootView will then show Welcome and the install
        // flow will lay down the correct engine + version marker.
        if let env = environment,
           env.folderPath == EngineManager.installDir.path,
           !EngineManager.isCurrentVersionInstalled {
            environment = nil
        }
    }

    /// Logos chosen up to 1.1.2 still point at the user's own file: copy the ones that
    /// are still there.
    private func keepChosenLogos() {
        var changed = false
        for idx in apps.indices {
            guard let path = apps[idx].artworkPath else { continue }
            let kept = CustomLogo.keep(path, for: apps[idx].id, in: Self.logosDir)
            guard kept != path else { continue }
            apps[idx].artworkPath = kept
            changed = true
        }
        if changed { save() }
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
        let payload = Persisted(environment: environment, apps: apps, steamLastUsed: steamLastUsed)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: Self.storeURL, options: .atomic)
        }
    }

    // MARK: Mutations

    /// Uninstalls all managed engines and emulators, then clears the configured environment
    /// so the user lands back on WelcomeView for a fresh setup.
    ///
    /// What is preserved:
    /// - `library.apps` (the game/tool library entries)
    /// - Wine prefixes in `Prefixes/` (per-app save data)
    /// - Astris user data: keys, prod.keys, firmware and game files live in the macOS
    ///   sandbox container (`~/Library/Containers/V380-Ori.Astris/`), which is never touched
    ///   by Unported. Only the managed `.app` bundle inside `Emulators/astris/` is removed.
    /// - Any emulator the user installed themselves in /Applications (Unported never wrote it).
    func resetEngines() async {
        let dirsToRemove = [EngineManager.installDir, EmulatorManager.emulatorsDir]
        let filesToRemove = [
            EngineManager.supportDir.appendingPathComponent("emulator_pins.json"),
            EngineManager.supportDir.appendingPathComponent("emulator_versions.json"),
        ]
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            for dir in dirsToRemove { try? fm.removeItem(at: dir) }
            for file in filesToRemove { try? fm.removeItem(at: file) }
        }.value
        environment = nil
        save()
    }

    func setEnvironment(_ env: EngineEnvironment) {
        environment = env
        save()
    }

    func addApp(_ app: WindowsApp) {
        apps.append(app)
        save()
    }

    func removeApp(_ app: WindowsApp) {
        apps.removeAll { $0.id == app.id }
        running.remove(app.id)
        CustomLogo.forget(app.id, in: Self.logosDir)
        save()
    }

    func markUsed(_ app: WindowsApp) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].lastUsedDate = Date()
        save()
    }

    /// Record that a (transient) Steam game was just launched, so it surfaces in
    /// "Recent". Keyed by appID since the tile itself isn't persisted.
    func markSteamUsed(appID: String) {
        steamLastUsed[appID] = Date()
        save()
    }

    /// Stamp the stored last-used dates onto freshly-scanned Steam game tiles.
    func applyingSteamLastUsed(_ games: [WindowsApp]) -> [WindowsApp] {
        games.map { game in
            guard let key = game.storeUsageKey, let date = steamLastUsed[key] else { return game }
            var stamped = game
            stamped.lastUsedDate = date
            return stamped
        }
    }

    func setCompatibilityRenderer(_ app: WindowsApp, _ on: Bool) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].useCompatibilityRenderer = on
        save()
    }

    func setVirtualDesktop(_ app: WindowsApp, _ on: Bool) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].disableVirtualDesktop = !on
        save()
    }

    func setMetalHUD(_ app: WindowsApp, _ on: Bool) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].metalHUDRaw = on
        save()
    }

    func setEmulator(_ app: WindowsApp, path: String?) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].emulatorPath = path
        save()
    }

    func setVirtualDesktopResolution(_ app: WindowsApp, _ resolution: String?) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].virtualDesktopResolutionRaw = resolution
        save()
    }

    func setCustomEnvironment(_ app: WindowsApp, _ env: [String: String]?) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[idx].customEnvironment = (env?.isEmpty ?? true) ? nil : env
        save()
    }

    /// Set or clear the user-chosen tile logo for an app. The image is copied: the
    /// chosen file can then be moved or deleted.
    func setArtworkPath(_ app: WindowsApp, _ path: String?) {
        guard let idx = apps.firstIndex(where: { $0.id == app.id }) else { return }
        if let path {
            apps[idx].artworkPath = CustomLogo.keep(path, for: app.id, in: Self.logosDir)
        } else {
            apps[idx].artworkPath = nil
            CustomLogo.forget(app.id, in: Self.logosDir)
        }
        save()
    }

    /// Latest stored copy of an app (flags may have changed since a view captured it).
    func current(_ app: WindowsApp) -> WindowsApp {
        apps.first(where: { $0.id == app.id }) ?? app
    }

    func prefixURL(for app: WindowsApp) -> URL {
        Self.prefixesDir.appendingPathComponent(app.safePrefixName, isDirectory: true)
    }

    /// Where this app's saves live: the Windows user's `AppData\Local` inside the
    /// per-app prefix (where GameMaker & most games save), falling back to the user
    /// profile or the prefix root.
    func savesURL(for app: WindowsApp) -> URL {
        let fm = FileManager.default
        let prefix = prefixURL(for: app)
        let usersDir = prefix.appendingPathComponent("drive_c/users")
        var isDir: ObjCBool = false
        if let users = try? fm.contentsOfDirectory(atPath: usersDir.path),
           let user = users.sorted().first(where: {
               $0 != "Public" && !$0.hasPrefix(".")
                   && fm.fileExists(atPath: usersDir.appendingPathComponent($0).path, isDirectory: &isDir)
                   && isDir.boolValue
           }) {
            let userDir = usersDir.appendingPathComponent(user)
            let local = userDir.appendingPathComponent("AppData/Local")
            if fm.fileExists(atPath: local.path) { return local }
            return userDir
        }
        return prefix
    }

    /// Build a WindowsApp from a dropped/selected file URL (Windows exe or game ROM).
    func makeApp(from url: URL) -> WindowsApp {
        let base = url.deletingPathExtension().lastPathComponent
        let pretty = base.replacingOccurrences(of: "_", with: " ").capitalized
        let ext = url.pathExtension.lowercased()
        let platform = WindowsApp.platform(forExtension: ext)
        let category: AppCategory = (ext == "msi") ? .tool : .game
        return WindowsApp(name: pretty.isEmpty ? url.lastPathComponent : pretty,
                          exePath: url.path,
                          category: category,
                          platform: platform)
    }
}
