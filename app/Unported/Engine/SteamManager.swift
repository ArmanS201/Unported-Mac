// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Observation

/// Installs and launches the Windows Steam client inside a dedicated, persistent
/// Wine prefix on the Apple GPTK engine (the same runtime games use: its D3DMetal is
/// what lets Steam's CEF UI render instead of showing a black window). Once
/// installed, Steam handles its own logins, game downloads and launches: just like
/// on a PC. The prefix is sandboxed at launch like every game.
@MainActor
@Observable
final class SteamManager {
    enum Phase: Equatable {
        case idle
        case downloading
        case installing
        case ready
        case failed(String)
    }
    var phase: Phase = .idle

    // MARK: Settings

    /// Apple Metal HUD (FPS / frame time) on Steam and its games. On by default.
    /// Toggled from the System page (`@AppStorage` on the same key).
    nonisolated static let metalHUDKey = "UnportedSteamMetalHUD"
    nonisolated static var metalHUDEnabled: Bool {
        UserDefaults.standard.object(forKey: metalHUDKey) as? Bool ?? true
    }

    // MARK: Locations

    static let prefixName = "steam"
    static var prefixURL: URL { AppLibrary.prefixesDir.appendingPathComponent(prefixName, isDirectory: true) }

    /// The prefix (client, games, saves) can live on another disk: see `StoragePlace`.
    static var storage: StoragePlace {
        StoragePlace(path: prefixURL, folderName: "Unported Steam",
                     subject: "Steam", contents: String(localized: "Steam and its games"))
    }

    /// Steam's default install location inside the prefix.
    static var steamDirHost: URL {
        prefixURL.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
    }
    static var steamExeHost: URL { steamDirHost.appendingPathComponent("steam.exe") }
    static let steamWinPath = #"C:\Program Files (x86)\Steam\steam.exe"#

    /// Steam's connection log: used to detect when the client is logged in and ready
    /// to accept game launches (`-applaunch`). The marker is a fresh `[Logged On …]
    /// RecvMsgClientLogOnResponse() : processing complete` line.
    static var connectionLogHost: URL {
        steamDirHost.appendingPathComponent("logs/connection_log.txt")
    }

    /// Steam's game-process log: every game process it starts and stops, by app id.
    /// How Unported follows a game after `-applaunch` (see `SteamGameProcessLog`).
    static var gameProcessLogHost: URL {
        steamDirHost.appendingPathComponent("logs/gameprocess_log.txt")
    }

    /// Official Steam client installer (small NSIS bootstrapper; supports `/S` silent).
    static let installerURL = URL(string: "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe")!

    /// Stable identity so the launcher can track Steam in its running-apps set.
    static let appID = UUID(uuidString: "57EA0000-0000-0000-0000-000000000001")!

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: steamExeHost.path) }

    // MARK: Remove

    /// True while the Windows client's prefix is being deleted (can take a while: games).
    var isRemoving = false

    /// Deletes the Windows client's whole prefix: client, installed games and their
    /// local saves, wherever the prefix is (this Mac or another disk). Steam Cloud saves
    /// stay on Valve's servers; the native macOS Steam is never touched. Refused while
    /// Steam runs. Returns true on success; `phase` holds the reason on failure.
    func removeWindowsClient(winePath: String?) async -> Bool {
        guard !WineRunner.isSteamClientRunning() else {
            phase = .failed(String(localized: "Quit Steam before removing it."))
            return false
        }
        isRemoving = true
        defer { isRemoving = false }
        // A wineserver can outlive Steam by a few seconds and still write to the prefix.
        if let winePath { await WineRunner.forceQuitSteamAndWait(winePath: winePath) }
        do {
            try await Self.storage.remove()
            phase = .idle
            return true
        } catch {
            phase = .failed((error as? DataStorage.StorageError)?.text ?? error.localizedDescription)
            return false
        }
    }

    // MARK: Self-update bootstrapper (the "stuck at a percentage" fix)

    /// Steam's `steam.cfg`, read from its install dir, controls the bootstrapper. Writing
    /// `BootStrapperInhibitAll=enable` is the standard Wine fix for a client self-update
    /// that freezes at a percentage and never finishes: Steam then boots with the client
    /// it already has (a recent build from SteamSetup) instead of looping on the download.
    /// Logins and game downloads are unaffected: only the client self-update is skipped.
    static var steamCfgHost: URL { steamDirHost.appendingPathComponent("steam.cfg") }

    static var isClientAutoUpdateInhibited: Bool {
        guard let s = try? String(contentsOf: steamCfgHost, encoding: .utf8) else { return false }
        return s.contains("BootStrapperInhibitAll=enable")
    }

    /// Stop the self-update bootstrapper (writes `steam.cfg`). Reversible via
    /// `allowClientAutoUpdate()`.
    static func inhibitClientAutoUpdate() {
        try? FileManager.default.createDirectory(at: steamDirHost, withIntermediateDirectories: true)
        try? "BootStrapperInhibitAll=enable\n".write(to: steamCfgHost, atomically: true, encoding: .utf8)
    }

    /// Re-enable Steam's client self-update (removes `steam.cfg`), so the next launch
    /// updates to the latest client again.
    static func allowClientAutoUpdate() {
        try? FileManager.default.removeItem(at: steamCfgHost)
    }

    // MARK: Native macOS Steam (preferred when already present)

    static let nativeBundleID = "com.valvesoftware.steam"

    /// A native macOS Steam install already on the Mac, if any. Preferred over the
    /// Windows client under Wine: it runs natively, with no emulation overhead.
    static func nativeSteamURL() -> URL? {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: nativeBundleID) { return u }
        let paths = ["/Applications/Steam.app",
                     (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Steam.app")]
        return paths.map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static var hasNativeSteam: Bool { nativeSteamURL() != nil }

    /// Phase of a native macOS Steam install started from the app.
    enum NativePhase: Equatable {
        case idle
        case downloading
        case installing
        case ready
        case failed(String)
    }
    var nativePhase: NativePhase = .idle

    /// Valve's official macOS Steam disk image, on the same CDN as the Windows
    /// installer above.
    static let nativeInstallerURL = URL(string: "https://cdn.cloudflare.steamstatic.com/client/installer/steam.dmg")!

    /// Where Steam.app is copied. `/Applications` is group-writable by admin users on
    /// a standard macOS install; when it isn't (standard account, managed Mac), we
    /// fall back to the user's own `~/Applications`, which always is.
    private static var nativeInstallDestinations: [URL] {
        [URL(fileURLWithPath: "/Applications"),
         URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)]
    }

    /// Downloads Valve's official `steam.dmg`, mounts it read-only, copies `Steam.app`
    /// out and unmounts. No admin password is needed: this is a plain copy into a
    /// directory the user can already write to, not a package install. Returns true on
    /// success; `nativePhase` holds the reason on failure.
    @discardableResult
    func installNative() async -> Bool {
        guard !Self.hasNativeSteam else { nativePhase = .ready; return true }
        let fm = FileManager.default
        var mounted: URL?
        defer { if let m = mounted { Task.detached { await Self.detach(m) } } }
        do {
            nativePhase = .downloading
            let (downloaded, response) = try await URLSession.shared.download(from: Self.nativeInstallerURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw SteamError(text: String(localized: "Could not download Steam (HTTP \(http.statusCode))."))
            }
            let dmg = fm.temporaryDirectory.appendingPathComponent("steam-\(UUID().uuidString).dmg")
            try? fm.removeItem(at: dmg)
            try fm.moveItem(at: downloaded, to: dmg)
            defer { try? fm.removeItem(at: dmg) }

            nativePhase = .installing
            // Mount at a private mountpoint so we never collide with a Steam.dmg the
            // user already has open in Finder.
            let mountPoint = fm.temporaryDirectory
                .appendingPathComponent("steam-mount-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            let attach = await Self.run("/usr/bin/hdiutil",
                                        ["attach", dmg.path, "-nobrowse", "-readonly", "-quiet",
                                         "-mountpoint", mountPoint.path])
            guard attach == 0 else {
                throw SteamError(text: String(localized: "Could not mount Steam's disk image."))
            }
            mounted = mountPoint

            let contents = (try? fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)) ?? []
            guard let source = contents.first(where: { $0.pathExtension == "app" }) else {
                throw SteamError(text: String(localized: "Steam.app not found in the disk image."))
            }

            var installed: URL?
            var lastError: String?
            for dir in Self.nativeInstallDestinations {
                let dest = dir.appendingPathComponent(source.lastPathComponent)
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: source, to: dest)
                    installed = dest
                    break
                } catch {
                    lastError = error.localizedDescription
                }
            }
            guard let dest = installed else {
                throw SteamError(text: String(localized: "Could not copy Steam.app. \(lastError ?? "")"))
            }
            // `nativeSteamURL()` also probes both destinations by path, so the app is
            // seen immediately: no wait for Launch Services to register the bundle.
            _ = dest
            nativePhase = .ready
            return true
        } catch {
            nativePhase = .failed((error as? SteamError)?.text ?? error.localizedDescription)
            return false
        }
    }

    private nonisolated static func detach(_ mountPoint: URL) async {
        _ = await run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"])
        try? FileManager.default.removeItem(at: mountPoint)
    }

    /// Run a command line tool to completion and return its exit code.
    private nonisolated static func run(_ executable: String, _ arguments: [String]) async -> Int32 {
        await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { cont.resume(returning: -1) }
        }
    }
    /// The running native Steam, if any. `excluding` drops an app that has just quit
    /// (from a `didTerminateApplication` notification) in case it is still listed.
    static func runningNativeSteam(excluding pid: pid_t? = nil) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == nativeBundleID && !$0.isTerminated && $0.processIdentifier != pid
        }
    }
    static var isNativeSteamRunning: Bool { runningNativeSteam() != nil }

    /// Brings the running native Steam forward. Opening its own bundle through Launch
    /// Services activates that instance (never a second one) and, like a Dock click,
    /// reopens its main window if it was closed.
    static func showNativeSteam() {
        guard let app = runningNativeSteam() else { return }
        if let url = app.bundleURL {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        } else {
            app.activate(from: .current, options: [.activateAllWindows])
        }
    }

    /// Brings the running Windows client's window forward by activating the Wine
    /// process that owns it: no new `steam.exe`, no prefix setup. False when no client
    /// window exists (Steam still starting, or closed to its menu bar icon).
    @discardableResult
    static func showWindowsClient() -> Bool {
        let clients = NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, app.activationPolicy != .prohibited else { return false }
            return SteamClientWindow.isClient(localizedName: app.localizedName,
                                              executableName: app.executableURL?.lastPathComponent,
                                              windowsName: windowsImageName(pid: app.processIdentifier))
        }
        guard !clients.isEmpty else { return false }
        guard let pid = SteamClientWindow.ownerToActivate(
                  windows: windowList(), clientPIDs: Set(clients.map(\.processIdentifier))),
              let app = clients.first(where: { $0.processIdentifier == pid }) else { return false }
        return app.activate(from: .current, options: [.activateAllWindows])
    }

    /// The windows of all apps. Only the on-screen list is ordered, front to back.
    static func windowList(onScreenOnly: Bool = false) -> [SteamClientWindow.Window] {
        let info = CGWindowListCopyWindowInfo([onScreenOnly ? .optionOnScreenOnly : .optionAll, .excludeDesktopElements],
                                              kCGNullWindowID)
            as? [[String: Any]] ?? []
        return info.compactMap { w -> SteamClientWindow.Window? in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return SteamClientWindow.Window(ownerPID: pid, layer: layer,
                                            width: bounds.width, height: bounds.height,
                                            isOnScreen: (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
                                            id: (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
        }
    }

    /// The `.exe` a Wine process runs, read from its command line (see
    /// `SteamClientWindow.windowsImageName`). Nil for a process of another user or
    /// one that already exited.
    nonisolated static func windowsImageName(pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return SteamClientWindow.windowsImageName(procArgs: Array(buffer.prefix(size)))
    }

    /// A synthetic library entry representing the Steam client.
    static func syntheticApp() -> WindowsApp {
        WindowsApp(id: appID, name: "Steam", exePath: steamExeHost.path,
                   category: .game, prefixName: prefixName)
    }

    private struct SteamError: Error { let text: String }

    // MARK: Install

    /// Downloads SteamSetup.exe and installs it silently into the Steam prefix, using
    /// the Apple GPTK engine (same runtime games use). Returns true on success; `phase`
    /// holds the reason on failure.
    @discardableResult
    func install(env: EngineEnvironment) async -> Bool {
        do {
            guard Self.storage.isAvailable else {
                throw SteamError(text: Self.storage.unavailableMessage)
            }
            guard let winePath = env.winePath else {
                throw SteamError(text: String(localized: "Wine engine not found. Set up the engine again."))
            }
            if let reason = Rosetta.blockingReason(forExecutable: winePath) {
                throw SteamError(text: reason)
            }
            phase = .downloading

            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("SteamSetup-\(UUID().uuidString).exe")
            let (downloaded, response) = try await URLSession.shared.download(from: Self.installerURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw SteamError(text: String(localized: "Could not download Steam (HTTP \(http.statusCode))."))
            }
            try? FileManager.default.removeItem(at: tmp)
            try FileManager.default.moveItem(at: downloaded, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }

            phase = .installing
            let prefix = Self.prefixURL
            try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            // Same D3DMetal environment as games: required so Steam renders properly.
            let environment = WineRunner.steamEnvironment(env: env, prefix: prefix)

            // First-time prefix init.
            if !FileManager.default.fileExists(atPath: prefix.appendingPathComponent("system.reg").path) {
                _ = await runWine(winePath, ["wineboot", "--init"], environment, prefix)
                await WinePrefix.waitUntilIdle(prefix, winePath: winePath)
            }
            // Run the installer from inside C:. A prefix that already ran Steam has its
            // Z: drive jailed (WineRunner.hardenPrefix), so a `/private/tmp/…` path is
            // invisible to Wine there and the silent install would do nothing.
            let installerHost = prefix.appendingPathComponent("drive_c/SteamSetup.exe")
            try? FileManager.default.removeItem(at: installerHost)
            try FileManager.default.copyItem(at: tmp, to: installerHost)
            defer { try? FileManager.default.removeItem(at: installerHost) }
            // Silent install of the Steam bootstrapper.
            let code = await runWine(winePath, [#"C:\SteamSetup.exe"#, "/S"], environment, prefix)
            // The installer's Wine session outlives it by about 4 s. A client started in it
            // stays on its loading logo forever (steamwebhelper never starts its renderer):
            // 5 times out of 5, 0 out of 4 once that session is over (2026-12-31).
            await WinePrefix.waitUntilIdle(prefix, winePath: winePath)

            guard Self.isInstalled else {
                throw SteamError(text: String(localized: "Steam not found after installation (code \(code)). Try again."))
            }
            phase = .ready
            return true
        } catch {
            phase = .failed((error as? SteamError)?.text ?? error.localizedDescription)
            return false
        }
    }

    /// Run a Wine command to completion and return its exit code.
    private func runWine(_ executable: String, _ arguments: [String],
                         _ environment: [String: String], _ currentDir: URL) async -> Int32 {
        await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            p.environment = environment
            WineHost.route(p)
            p.currentDirectoryURL = currentDir
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { cont.resume(returning: -1) }
        }
    }
}
