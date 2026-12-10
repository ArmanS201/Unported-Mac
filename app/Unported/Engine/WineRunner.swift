// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Observation

/// Live state of a single launch attempt, observed by the launch sheet.
@MainActor
@Observable
final class LaunchSession: Identifiable {
    nonisolated let id = UUID()

    enum Phase: Equatable {
        case installingEmulator(Double)  // downloading the built-in console emulator
        case preparingPrefix   // first run for this app: creating the Wine prefix
        case waitingForSteam   // auto-starting Steam, waiting until it's logged in
        case launching         // spawning wine + the .exe
        case running           // the Windows app is up
        case handedOffToSteam  // -applaunch helper handed the game to Steam, then exited
        case finished(Int32)   // process exited (code)
        case failed(String)    // could not launch
    }

    let app: WindowsApp
    var phase: Phase = .launching
    var progress: Double = 0
    /// Rolling tail of stdout/stderr lines for the diagnostics view.
    var log: [String] = []

    fileprivate var process: Process?
    /// Retains the KVO observer for "open with" native launches (e.g. Astris).
    fileprivate var nativeObserver: AnyObject?
    /// For a game handed to Steam (`-applaunch`): the executable Steam started for it
    /// (`tf_win64.exe`), read from Steam's game-process log. Unported doesn't own that
    /// process, so this name is what "Quitter l'app" uses to close it.
    fileprivate(set) var steamGameExecutable: String?

    init(app: WindowsApp) { self.app = app }

    fileprivate func appendLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        log.append(trimmed)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }
}

/// Launches Windows executables through the Game Porting Toolkit's Wine,
/// one dedicated prefix per app.
@MainActor
final class WineRunner {
    static let shared = WineRunner()

    /// `onExit` fires on the main actor when the Windows process terminates,
    /// so the caller can clear its running-state bookkeeping.
    func launch(_ app: WindowsApp,
                env: EngineEnvironment,
                onExit: @escaping @MainActor () -> Void = {}) -> LaunchSession {
        // Console / Switch games whose emulator is a native macOS app skip Wine entirely.
        if app.needsEmulator, app.emulatorIsNative {
            return launchNative(app, onExit: onExit)
        }

        let session = LaunchSession(app: app)
        guard let winePath = env.winePath else {
            session.phase = .failed(String(localized: "Wine binary not found. Set up the engine again."))
            return session
        }
        if let reason = Rosetta.blockingReason(forExecutable: winePath) {
            session.phase = .failed(reason)
            return session
        }

        // Emulated platforms (console / Switch) launch a Windows emulator .exe under
        // Wine, with the ROM passed as an argument. Windows apps run their .exe directly.
        let programURL: URL   // what Wine actually executes
        let romURL: URL?      // the ROM/disc image to hand the emulator, if any
        if app.needsEmulator {
            guard let emu = app.emulatorPath, FileManager.default.fileExists(atPath: emu) else {
                session.phase = .failed(String(localized: "No emulator is set up for this \(app.platform.label) game. Choose an emulator (a native .app or a Windows .exe emulator) to open it."))
                return session
            }
            programURL = URL(fileURLWithPath: emu)
            romURL = app.exeURL
        } else {
            programURL = app.exeURL
            romURL = nil
        }

        let prefixURL = AppLibrary.prefixesDir.appendingPathComponent(app.safePrefixName, isDirectory: true)
        var environment = Self.buildEnvironment(env: env, prefix: prefixURL,
                                                compatibility: app.compatibilityRenderer)
        // Apple Metal HUD (real FPS / frame-time overlay drawn on the game itself).
        environment["MTL_HUD_ENABLED"] = app.metalHUD ? "1" : "0"
        // Per-game environment overrides (advanced) win over the computed defaults.
        app.customEnvironment?.forEach { environment[$0] = $1 }
        let workDir = programURL.deletingLastPathComponent()
        let virtualDesktop = app.virtualDesktop
        let desktopResolution = app.virtualDesktopResolution

        Task.detached(priority: .userInitiated) {
            let needsPrefix = !FileManager.default.fileExists(atPath: prefixURL.appendingPathComponent("system.reg").path)

            if needsPrefix {
                await MainActor.run {
                    session.phase = .preparingPrefix
                    session.progress = 0.1
                    session.appendLog(String(localized: "Creating the Wine prefix (first launch, this may take a minute)…"))
                }
                try? FileManager.default.createDirectory(at: prefixURL, withIntermediateDirectories: true)
                let code = await Self.runToCompletion(executable: winePath,
                                                      arguments: ["wineboot", "--init"],
                                                      environment: environment,
                                                      currentDir: prefixURL,
                                                      session: session)
                if code != 0 {
                    await MainActor.run {
                        session.phase = .failed(String(localized: "Could not initialize the Wine prefix (code \(code))."))
                        onExit()
                    }
                    return
                }
            }

            // Migrate prefixes built by an older engine (e.g. Wine 7.7 → 9.0). Without
            // this, an engine upgrade leaves existing prefixes stamped with the old Wine
            // version, which can misbehave (stale registry, missing builtin DLLs). A
            // freshly-init'd prefix is already current, so we only run `wineboot --update`
            // for pre-existing ones. The marker makes this run exactly once per prefix.
            let engineMarker = prefixURL.appendingPathComponent(".unported_engine_v4_applegptk")
            if !FileManager.default.fileExists(atPath: engineMarker.path) {
                if !needsPrefix {
                    await MainActor.run {
                        session.phase = .preparingPrefix
                        session.appendLog(String(localized: "Updating the prefix for the new Wine engine…"))
                    }
                    _ = await Self.runToCompletion(executable: winePath,
                                                   arguments: ["wineboot", "--update"],
                                                   environment: environment,
                                                   currentDir: prefixURL,
                                                   session: session)
                }
                FileManager.default.createFile(atPath: engineMarker.path, contents: nil)
            }
            await Self.ensureEmulatedModeset(winePath: winePath, prefix: prefixURL,
                                             environment: environment, session: session)
            _ = MetalFXDLSS.ensureNVAPIBuiltin(wineLib: MetalFXDLSS.wineLib(forWineAt: winePath))

            // Security hardening: cut the Windows side's access to the real disk,
            // then expose only the program's own folder via a dedicated drive.
            Self.hardenPrefix(prefixURL)
            let dosExe = Self.mapFileDrive(prefix: prefixURL, fileURL: programURL, letter: "y")
            // Emulated games also need their ROM reachable: map its folder to its own
            // drive (a .cue references sibling .bin files, so we expose the whole folder).
            let dosRom = romURL.map { Self.mapFileDrive(prefix: prefixURL, fileURL: $0, letter: "x") }

            await MainActor.run {
                session.phase = .launching
                session.progress = 0.6
                session.appendLog(String(localized: "Starting \(programURL.lastPathComponent) under Wine…"))
            }

            // Program + optional ROM argument.
            let program = dosRom.map { [dosExe, $0] } ?? [dosExe]

            // Contain the game in a single Wine virtual desktop window unless disabled.
            let arguments: [String]
            if virtualDesktop {
                arguments = ["explorer", "/desktop=Unported,\(desktopResolution)"] + program
            } else {
                arguments = program
            }

            // In virtual-desktop mode the tracked process is explorer.exe, not the game.
            // Pass the exe name so spawnApp can wait for the game process to exit too.
            await Self.spawnApp(executable: winePath,
                                arguments: arguments,
                                environment: environment,
                                currentDir: workDir,
                                session: session,
                                gameExeName: virtualDesktop ? programURL.lastPathComponent : nil,
                                onExit: onExit)
        }

        return session
    }

    // MARK: - Native macOS emulators

    /// Launches a console/Switch ROM through a native macOS emulator (a `.app`
    /// bundle or Unix binary) — no Wine, no drive jail. The emulator reads the
    /// ROM straight from its real path, so it runs at full native speed.
    func launchNative(_ app: WindowsApp,
                      onExit: @escaping @MainActor () -> Void = {}) -> LaunchSession {
        let session = LaunchSession(app: app)
        guard let emu = app.emulatorPath, FileManager.default.fileExists(atPath: emu) else {
            session.phase = .failed(String(localized: "No emulator is set up for this \(app.platform.label) game."))
            return session
        }
        let exeURL = Self.nativeExecutable(in: URL(fileURLWithPath: emu))
        let romPath = app.exeURL.path
        session.phase = .launching
        session.progress = 0.5

        Task.detached(priority: .userInitiated) {
            await MainActor.run {
                session.appendLog(String(localized: "Starting \(URL(fileURLWithPath: emu).lastPathComponent) (native macOS emulator)…"))
            }
            await Self.spawnApp(executable: exeURL.path,
                                arguments: [romPath],
                                environment: ProcessInfo.processInfo.environment,
                                currentDir: exeURL.deletingLastPathComponent(),
                                session: session,
                                onExit: onExit)
        }
        return session
    }

    /// Launches a console ROM through the matching built-in native emulator
    /// (Dolphin or Astris), downloading & installing it automatically on first use.
    /// No Wine, no manual emulator pick. (PS1 and retro systems route to an in-app
    /// libretro core instead — see EmulatorCoreManager.)
    func launchConsoleAuto(_ app: WindowsApp,
                           onExit: @escaping @MainActor () -> Void = {}) -> LaunchSession {
        let session = LaunchSession(app: app)
        guard let emu = EmulatorManager.emulator(for: app) else {
            session.phase = .failed(String(localized: "No built-in emulator handles this format."))
            return session
        }
        // Skip the "installing" step entirely if the emulator is already on the Mac.
        session.phase = EmulatorManager.isAvailable(emu) ? .launching : .installingEmulator(0)
        let romURL = app.exeURL

        Task.detached(priority: .userInitiated) {
            let installed = await EmulatorManager.shared.ensure(emu) { p in
                Task { @MainActor in
                    session.phase = .installingEmulator(p)
                    session.progress = p
                }
            }
            guard let appURL = installed else {
                await MainActor.run {
                    session.phase = .failed(EmulatorManager.shared.lastError ?? String(localized: "Could not install \(emu.name)."))
                    onExit()
                }
                return
            }

            await MainActor.run {
                session.phase = .launching
                session.progress = 0.6
                session.appendLog(String(localized: "Starting \(emu.name) (built-in emulator)…"))
            }

            switch emu.launch {
            case .process(let argv):
                let exeURL = Self.nativeExecutable(in: appURL)
                let args = argv.map { $0 == "{ROM}" ? romURL.path : $0 }
                await Self.spawnApp(executable: exeURL.path,
                                    arguments: args,
                                    environment: ProcessInfo.processInfo.environment,
                                    currentDir: exeURL.deletingLastPathComponent(),
                                    session: session,
                                    onExit: onExit)
            case .openWith:
                await Self.openROM(romURL, withApp: appURL, session: session, onExit: onExit)
            }
        }
        return session
    }

    /// Hand a ROM to a native app via LaunchServices (used by Astris, which is
    /// sandboxed — "open with" grants it read access to the ROM and sets up its
    /// container) and track its lifetime via KVO on the app.
    @MainActor
    private static func openROM(_ rom: URL, withApp appURL: URL,
                                session: LaunchSession,
                                onExit: @escaping @MainActor () -> Void) async {
        do {
            let running = try await NSWorkspace.shared.open([rom], withApplicationAt: appURL,
                                                            configuration: NSWorkspace.OpenConfiguration())
            session.phase = .running
            session.progress = 1.0
            // `[weak session]` breaks the retain cycle session → nativeObserver →
            // observer → this closure → session (which otherwise leaks both the
            // session and the observer forever, since nativeObserver is never nil'd).
            session.nativeObserver = RunningAppObserver(app: running) { [weak session] in
                Task { @MainActor in
                    if case .running = session?.phase { session?.phase = .finished(0) }
                    onExit()
                }
            }
        } catch {
            session.phase = .failed(String(localized: "Could not open with \(appURL.lastPathComponent): \(error.localizedDescription)"))
            onExit()
        }
    }

    /// Resolve the runnable binary for a native emulator: the inner executable of a
    /// `.app` bundle, or the path itself for a plain Unix binary.
    private nonisolated static func nativeExecutable(in url: URL) -> URL {
        guard url.pathExtension.lowercased() == "app" else { return url }
        let macOS = url.appendingPathComponent("Contents/MacOS")
        if let info = Bundle(url: url)?.infoDictionary,
           let exe = info["CFBundleExecutable"] as? String {
            return macOS.appendingPathComponent(exe)
        }
        return macOS.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
    }

    // MARK: - Steam

    /// Launches the Steam client from its dedicated, persistent prefix on Apple's Game
    /// Porting Toolkit engine (Wine + Apple's D3DMetal) — the same runtime games use.
    ///
    /// D3DMetal is what makes Steam usable, found empirically, screenshot by screenshot:
    ///   • With D3DMetal: Steam's CEF UI renders correctly (D3DMetal gives ANGLE a real
    ///     D3D11→Metal device). Login works, the game library shows.
    ///   • Upstream WineHQ: had no D3DMetal, so ANGLE fell back to a GL path capped at
    ///     GLES 2.0 → the whole Steam window painted solid black. Unusable.
    /// A transient "Unexpected Transport Error" dialog (0x3008/0x3025) may appear at
    /// startup on older Wine bases; clear it with "Continue Anyway". Steam then runs
    /// normally — logins, downloads, games.
    func launchSteam(app: WindowsApp,
                     env: EngineEnvironment,
                     onExit: @escaping @MainActor () -> Void = {}) -> LaunchSession {
        let session = LaunchSession(app: app)
        guard SteamManager.storage.isAvailable else {
            session.phase = .failed(SteamManager.storage.unavailableMessage)
            return session
        }
        guard let winePath = env.winePath else {
            session.phase = .failed(String(localized: "Wine engine not found. Set up the engine again."))
            return session
        }
        if let reason = Rosetta.blockingReason(forExecutable: winePath) {
            session.phase = .failed(reason)
            return session
        }
        let prefixURL = SteamManager.prefixURL
        // Same D3DMetal environment as games, plus the Steam overlay disabled (see
        // steamEnvironment) — that's what lets Steam render AND its games actually start.
        let environment = Self.steamEnvironment(env: env, prefix: prefixURL)
        let workDir = SteamManager.steamDirHost
        let steamWinPath = SteamManager.steamWinPath

        Task.detached(priority: .userInitiated) {
            // Sandbox the Windows side away from the user's real files; Steam keeps
            // everything (downloads, saves) inside its own prefix.
            Self.hardenPrefix(prefixURL)
            // Without this the current Steam client's webhelper aborts on startup and
            // Steam relaunches it every 10 seconds forever (see KernelBasePatch).
            if KernelBasePatch.ensure(forWineAt: winePath) {
                await MainActor.run { session.appendLog(String(localized: "Engine prepared for the current Steam client.")) }
            }
            _ = MetalFXDLSS.ensureNVAPIBuiltin(wineLib: MetalFXDLSS.wineLib(forWineAt: winePath))
            await Self.ensureAngleEnv(winePath: winePath, prefix: prefixURL,
                                            environment: environment, session: session)
            await Self.ensureHUDEnv(winePath: winePath, prefix: prefixURL,
                                     environment: environment, session: session)
            await Self.ensureDLSSEnv(winePath: winePath, prefix: prefixURL,
                                     environment: environment, session: session)
            await Self.ensureEmulatedModeset(winePath: winePath, prefix: prefixURL,
                                             environment: environment, session: session)

            await MainActor.run {
                session.phase = .launching
                session.progress = 0.6
                session.appendLog(String(localized: "Starting Steam (Apple GPTK / D3DMetal)…"))
                session.appendLog(String(localized: "The Steam window usually takes 1 to 2 minutes to appear. Don't relaunch Steam in the meantime."))
            }
            // No CEF workaround flags: with D3DMetal, Steam picks its own software-ANGLE
            // path and renders fine. Launch directly (not in a virtual desktop) —
            // Steam spawns several windows and relaunches itself.
            await Self.spawnSteamClient(executable: winePath,
                                        arguments: [steamWinPath],
                                        environment: environment,
                                        currentDir: workDir,
                                        session: session,
                                        onExit: onExit)
        }
        return session
    }

    /// Launches an installed Steam game by telling the Steam client to start it:
    /// `steam.exe -applaunch <appid>`. This `steam.exe` is a thin control process — it
    /// hands the request to the running client and exits within a second. The game's
    /// own lifetime is then followed through Steam's `gameprocess_log.txt` (Steam logs
    /// every game process it starts and stops), so the session goes `.handedOffToSteam`
    /// → `.running` → `.finished` like a game Unported spawned itself.
    ///
    /// `steamRunning` says whether a client process is already alive (started by this
    /// app or adopted). If it is but not logged in yet (a client started a moment ago
    /// takes 1–2 minutes), the hand-off waits for the login; a `-applaunch` sent to a
    /// client still logging in is otherwise silently dropped.
    func launchSteamGame(app: WindowsApp,
                         appID: String,
                         env: EngineEnvironment,
                         steamRunning: Bool,
                         onExit: @escaping @MainActor () -> Void = {}) -> LaunchSession {
        let session = LaunchSession(app: app)
        guard SteamManager.storage.isAvailable else {
            session.phase = .failed(SteamManager.storage.unavailableMessage)
            return session
        }
        guard let winePath = env.winePath else {
            session.phase = .failed(String(localized: "Wine engine not found. Set up the engine again."))
            return session
        }
        if let reason = Rosetta.blockingReason(forExecutable: winePath) {
            session.phase = .failed(reason)
            return session
        }
        let prefixURL = SteamManager.prefixURL
        let environment = Self.steamEnvironment(env: env, prefix: prefixURL)
        let workDir = SteamManager.steamDirHost
        let steamWinPath = SteamManager.steamWinPath
        let connectionLog = SteamManager.connectionLogHost
        let gameLog = SteamManager.gameProcessLogHost
        // Steam appends what follows the appid to the game's command line.
        let screen = Self.mainScreenSize()
        let gameArguments = FullscreenFit.steamGameArguments(
            installDir: SteamLibrary.installDir(appID: appID, steamPrefix: prefixURL),
            width: screen.width, height: screen.height)

        // Capture the connection-log size NOW (Steam was just told to start), so the
        // readiness check only looks at lines from this fresh session, never a stale
        // "Logged On" from a previous run.
        let logStartOffset = Self.fileSize(connectionLog)

        Task.detached(priority: .userInitiated) {
            KernelBasePatch.ensure(forWineAt: winePath)
            _ = MetalFXDLSS.ensureNVAPIBuiltin(wineLib: MetalFXDLSS.wineLib(forWineAt: winePath))
            await Self.ensureAngleEnv(winePath: winePath, prefix: prefixURL,
                                            environment: environment, session: session)
            await Self.ensureHUDEnv(winePath: winePath, prefix: prefixURL,
                                     environment: environment, session: session)
            await Self.ensureDLSSEnv(winePath: winePath, prefix: prefixURL,
                                     environment: environment, session: session)
            let loggedOn = steamRunning && SteamConnectionLog.isLoggedOn(logAt: connectionLog)
            if !loggedOn {
                await MainActor.run {
                    session.phase = .waitingForSteam
                    session.progress = 0.2
                    session.appendLog(steamRunning
                        ? String(localized: "Steam is still starting… sign in if Steam asks you to.")
                        : String(localized: "Starting Steam… sign in if Steam asks you to."))
                }
                let ready = await Self.waitForSteamReady(log: connectionLog,
                                                         fromOffset: logStartOffset,
                                                         timeout: 300)
                if !ready {
                    guard steamRunning else {
                        await MainActor.run {
                            session.phase = .failed(String(localized: "Steam did not finish signing in in time. Once you are signed in to Steam, launch the game again."))
                            onExit()
                        }
                        return
                    }
                    // A client that is up but never reported a login (offline mode,
                    // unreadable log): hand the launch over anyway and let Steam decide.
                    await MainActor.run {
                        session.appendLog(String(localized: "Steam sign-in not confirmed; the launch was passed on anyway."))
                    }
                } else {
                    // Steam is logged in; give it a moment to settle before handing it the launch.
                    try? await Task.sleep(for: .seconds(2))
                }
            }

            await Self.ensureEmulatedModeset(winePath: winePath, prefix: prefixURL,
                                             environment: environment, session: session)

            // Only lines Steam appends from here on describe THIS launch.
            let gameLogOffset = Self.fileSize(gameLog)
            await MainActor.run {
                session.phase = .launching
                session.progress = 0.6
                session.appendLog(String(localized: "Launching \(app.name) via Steam (app \(appID))…"))
                if !gameArguments.isEmpty {
                    session.appendLog(String(localized: "Source engine: borderless window at screen size (\(screen.width)x\(screen.height))."))
                }
            }
            let handedOff = await Self.spawnSteamHandoff(executable: winePath,
                                                         arguments: [steamWinPath, "-applaunch", appID] + gameArguments,
                                                         environment: environment,
                                                         currentDir: workDir,
                                                         session: session,
                                                         onExit: onExit)
            guard handedOff else { return }
            await Self.trackSteamGame(appID: appID, log: gameLog, fromOffset: gameLogOffset,
                                      session: session, onExit: onExit)
        }
        return session
    }

    /// Follows a game Steam started for us through `gameprocess_log.txt`: the session
    /// becomes `.running` when Steam reports the game's process (with its executable
    /// name, for "Quitter l'app"), and `.finished` when Steam drops the game from its
    /// running list. Steam may first download an update or show a dialog, so the start
    /// is awaited for a long while; if it never comes, the session simply ends as
    /// "handed off". A Steam client that quits meanwhile ends the session too.
    private nonisolated static func trackSteamGame(appID: String, log: URL, fromOffset: UInt64,
                                                   session: LaunchSession,
                                                   onExit: @escaping @MainActor () -> Void) async {
        let startDeadline = Date().addingTimeInterval(10 * 60)
        var started = false
        var finished = false
        while !finished {
            try? await Task.sleep(for: .seconds(1))
            let text = Self.appendedText(of: log, fromOffset: fromOffset)
            let events = SteamGameProcessLog.events(for: appID, in: text)
            if !started, case .started(let exe)? = events.first(where: { if case .started = $0 { return true } else { return false } }) {
                started = true
                await MainActor.run {
                    session.steamGameExecutable = exe
                    session.progress = 1.0
                    session.appendLog(String(localized: "Steam started \(exe)."))
                    if session.phase == .handedOffToSteam { session.phase = .running }
                }
            }
            if started, events.last == .stopped {
                finished = true
            } else if started, !Self.isSteamClientRunning() {
                finished = true   // Steam quit under the game: nothing left to follow
            } else if !started, Date() > startDeadline {
                // Steam never started the game (dialog dismissed, download cancelled…).
                await MainActor.run { onExit() }
                return
            }
            // The user may have closed the sheet with "Quitter": nothing left to follow.
            if await MainActor.run(body: { session.phase != .running && session.phase != .handedOffToSteam }) { return }
        }
        await MainActor.run {
            if session.phase == .running { session.phase = .finished(0) }
            onExit()
        }
    }

    /// Text appended to a log file past `fromOffset` (empty if unreadable).
    private nonisolated static func appendedText(of url: URL, fromOffset: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: fromOffset)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Write `ANGLE_DEFAULT_PLATFORM=swiftshader` into the prefix's Windows registry
    /// (`HKCU\Environment`), so **every** process Wine starts in this prefix inherits
    /// it — including games Steam spawns. A plain Unix env var does *not* survive the
    /// hand-off through Steam's process tree (verified: a game launched by Steam with
    /// the Unix var set still crashed its Chromium renderer on `Could not create D3D11
    /// device`), but a registry env var does (Wine injects it into each new process).
    /// This is what makes Electron/Chromium Steam games render via software SwiftShader
    /// instead of dying at window creation. Marker-gated: runs once per prefix.
    private nonisolated static func ensureAngleEnv(winePath: String,
                                                         prefix: URL,
                                                         environment: [String: String],
                                                         session: LaunchSession) async {
        let platform = environment["ANGLE_DEFAULT_PLATFORM"] ?? "swiftshader"
        // The marker carries the platform, so switching engines (GPTK ↔ modern Wine)
        // re-writes the registry instead of leaving the previous engine's value behind.
        let marker = prefix.appendingPathComponent(".unported_angle_\(platform)")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        _ = await runToCompletion(executable: winePath,
                                  arguments: ["reg", "add", #"HKCU\Environment"#,
                                              "/v", "ANGLE_DEFAULT_PLATFORM",
                                              "/d", platform, "/f"],
                                  environment: environment,
                                  currentDir: prefix,
                                  session: session)
        FileManager.default.createFile(atPath: marker.path, contents: nil)
    }

    /// Mirror the Metal HUD setting into the prefix's `HKCU\Environment`, for the same
    /// reason as `ensureAngleEnv`: a Unix env var doesn't survive the hand-off through
    /// Steam's process tree, a registry env var does. Steam reads it when it starts, so
    /// for games launched by Steam a change applies from the next Steam start. The
    /// marker carries the value, so it's rewritten only when the setting changes.
    private nonisolated static func ensureHUDEnv(winePath: String,
                                                 prefix: URL,
                                                 environment: [String: String],
                                                 session: LaunchSession) async {
        let value = environment["MTL_HUD_ENABLED"] == "1" ? "1" : "0"
        let marker = prefix.appendingPathComponent(".unported_hud_\(value)")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        _ = await runToCompletion(executable: winePath,
                                  arguments: ["reg", "add", #"HKCU\Environment"#,
                                              "/v", "MTL_HUD_ENABLED",
                                              "/d", value, "/f"],
                                  environment: environment,
                                  currentDir: prefix,
                                  session: session)
        try? FileManager.default.removeItem(at: prefix.appendingPathComponent(".unported_hud_\(value == "1" ? "0" : "1")"))
        FileManager.default.createFile(atPath: marker.path, contents: nil)
    }

    /// Turn on Wine's display mode emulation in the prefix (see `FullscreenFit`), so no
    /// game ever switches the real monitor's mode. win32u reads the value when each
    /// process starts, so games Steam spawns pick it up without restarting Steam.
    /// Marker-gated, and the marker is only written once `reg add` succeeded.
    private nonisolated static func ensureEmulatedModeset(winePath: String,
                                                          prefix: URL,
                                                          environment: [String: String],
                                                          session: LaunchSession) async {
        let marker = prefix.appendingPathComponent(".unported_emulate_modeset")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let code = await runToCompletion(executable: winePath,
                                         arguments: FullscreenFit.emulateModesetArguments,
                                         environment: environment,
                                         currentDir: prefix,
                                         session: session)
        if code == 0 { FileManager.default.createFile(atPath: marker.path, contents: nil) }
    }

    /// Mirror the DLSS switch into the prefix's `HKCU\Environment` (see `MetalFXDLSS`), for
    /// the games Steam spawns. Like the HUD, it applies from the next Steam start. The
    /// marker is written once the state is in place: every `reg add` succeeded, or the
    /// deletes ran (a value already absent makes `reg delete` fail, which is fine).
    private nonisolated static func ensureDLSSEnv(winePath: String,
                                                  prefix: URL,
                                                  environment: [String: String],
                                                  session: LaunchSession) async {
        let enabled = MetalFXDLSS.isEnabled
        let marker = prefix.appendingPathComponent(MetalFXDLSS.marker(enabled: enabled))
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        var allAdded = true
        for command in MetalFXDLSS.registryCommands(enabled: enabled) {
            let code = await runToCompletion(executable: winePath, arguments: command,
                                             environment: environment, currentDir: prefix,
                                             session: session)
            if code != 0 { allAdded = false }
        }
        guard allAdded || !enabled else { return }
        try? FileManager.default.removeItem(at: prefix.appendingPathComponent(MetalFXDLSS.marker(enabled: !enabled)))
        FileManager.default.createFile(atPath: marker.path, contents: nil)
    }

    /// Size of the main display (the one with the menu bar, Wine's `DISPLAY1`) in points,
    /// which is what Wine reports to games outside Retina mode.
    private static func mainScreenSize() -> (width: Int, height: Int) {
        let size = CGDisplayBounds(CGMainDisplayID()).size
        return (Int(size.width.rounded()), Int(size.height.rounded()))
    }

    /// Current size of a file in bytes, or 0 if it doesn't exist.
    private nonisolated static func fileSize(_ url: URL) -> UInt64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Poll Steam's connection log until a fresh login-complete marker appears (the
    /// client is then ready to accept `-applaunch`). Only content appended past
    /// `fromOffset` is considered, so a previous session's marker never matches.
    /// Returns false on timeout.
    private nonisolated static func waitForSteamReady(log url: URL,
                                                      fromOffset: UInt64,
                                                      timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                try? handle.seek(toOffset: fromOffset)
                let data = (try? handle.readToEnd()) ?? Data()
                if SteamConnectionLog.containsFreshLogin(String(decoding: data, as: UTF8.self)) {
                    return true
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Steam's launch environment: the standard D3DMetal game environment, plus two
    /// fixes that let Steam *and the games it spawns* actually run (env vars are
    /// inherited by every child process Steam launches, so this covers both the in-app
    /// "Launch" path and Steam's own PLAY button):
    ///
    /// 1. **`ANGLE_DEFAULT_PLATFORM=swiftshader`** — makes Chromium/ANGLE use the pure
    ///    software SwiftShader backend instead of trying (and failing) to create a
    ///    D3D11 device under Wine. This is the fix for Electron/Chromium-based games
    ///    (e.g. GeoGuessr) that started, registered Steam, then died at window
    ///    creation: their renderer process crashed on `eglInitialize: No available
    ///    renderers` / `Could not create D3D11 device`. Verified by log: with this set,
    ///    every EGL/ANGLE init error disappears. It's exactly the path Steam already
    ///    forces for its own web helper. Native DirectX games are unaffected — they use
    ///    D3DMetal directly, not ANGLE.
    /// 2. **Steam overlay disabled** (`gameoverlayrenderer`) — the overlay DLL injected
    ///    into each game frequently crashes it on Wine; the in-game Shift+Tab overlay
    ///    doesn't work under Wine anyway.
    static func steamEnvironment(env: EngineEnvironment, prefix: URL) -> [String: String] {
        var e = buildEnvironment(env: env, prefix: prefix, compatibility: false)
        e["ANGLE_DEFAULT_PLATFORM"] = "swiftshader"
        e["MTL_HUD_ENABLED"] = SteamManager.metalHUDEnabled ? "1" : "0"   // Apple Metal HUD (FPS overlay)
        let overlayOff = "gameoverlayrenderer,gameoverlayrenderer64=d"
        if let existing = e["WINEDLLOVERRIDES"], !existing.isEmpty {
            e["WINEDLLOVERRIDES"] = existing + ";" + overlayOff
        } else {
            e["WINEDLLOVERRIDES"] = overlayOff
        }
        return e
    }

    // MARK: - Prefix hardening (sandbox the Windows side)

    /// Removes the Windows environment's access to the user's real files:
    /// (1) redirects the `Z:` drive (which Wine maps to the whole filesystem `/`)
    ///     to a bounded, empty folder inside the prefix — Wine still finds a Z:
    ///     drive (its internals expect one) but it can no longer traverse to `/`,
    /// (2) replaces the desktop-integration symlinks (Desktop/Documents/Downloads…)
    ///     — which point at the real home folders — with empty, prefix-local folders.
    /// Idempotent: safe to run before every launch.
    ///
    /// SCOPE / LIMITATION: this is best-effort containment of a *cooperative* app —
    /// it shrinks what a normal Windows program sees through Wine's drive mapping to
    /// its own folder (+ Y:/X:). It is NOT a security boundary: the `wine` process
    /// runs unsandboxed as the user, so a *deliberately malicious* binary could
    /// still re-add a drive or call native code to reach the real filesystem. A hard
    /// boundary would need an OS sandbox (seatbelt/`sandbox-exec`), which Wine does
    /// not tolerate. Treat untrusted executables accordingly (see the quarantine
    /// warning in LibraryView before launching internet-downloaded `.exe`s).
    private nonisolated static func hardenPrefix(_ prefix: URL) {
        let fm = FileManager.default

        // (1) Re-point Z: to a jailed, empty directory inside the prefix.
        let zJail = prefix.appendingPathComponent("drive_z_jail", isDirectory: true)
        try? fm.createDirectory(at: zJail, withIntermediateDirectories: true)
        let zLink = prefix.appendingPathComponent("dosdevices/z:")
        try? fm.removeItem(at: zLink)
        try? fm.createSymbolicLink(at: zLink, withDestinationURL: zJail)

        // (1b) Drop drive letters Wine's mountmgr added for volumes that aren't the
        // user's (cryptexes, simulator images) or that no longer exist. See PrefixDrives.
        let dosdevices = prefix.appendingPathComponent("dosdevices")
        if let entries = try? fm.contentsOfDirectory(atPath: dosdevices.path) {
            for name in entries {
                let link = dosdevices.appendingPathComponent(name)
                guard let dest = try? fm.destinationOfSymbolicLink(atPath: link.path) else { continue }
                let absolute = dest.hasPrefix("/") ? dest : dosdevices.appendingPathComponent(dest).standardizedFileURL.path
                let exists = fm.fileExists(atPath: absolute)
                if PrefixDrives.isStale(name: name, destination: absolute, exists: exists) {
                    try? fm.removeItem(at: link)
                }
            }
        }

        // (2) Scrub user-profile symlinks that escape the prefix.
        let usersDir = prefix.appendingPathComponent("drive_c/users")
        guard let users = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil) else { return }
        for user in users {
            guard let entries = try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for entry in entries {
                let isLink = (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
                guard isLink else { continue }
                // Replace the symlink (→ real ~/Desktop, etc.) with an empty local folder.
                try? fm.removeItem(at: entry)
                try? fm.createDirectory(at: entry, withIntermediateDirectories: true)
            }
        }
    }

    /// Maps a file's parent folder to a dedicated drive letter and returns the DOS
    /// path to it (e.g. `Y:\game.exe`). With `Z:` removed, this is how Wine reaches
    /// the file — and the app only sees that one folder, not your whole disk.
    private nonisolated static func mapFileDrive(prefix: URL, fileURL: URL, letter: String) -> String {
        let fm = FileManager.default
        let dosdevices = prefix.appendingPathComponent("dosdevices")
        try? fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        let link = dosdevices.appendingPathComponent("\(letter):")
        try? fm.removeItem(at: link)
        try? fm.createSymbolicLink(at: link, withDestinationURL: fileURL.deletingLastPathComponent())
        return "\(letter.uppercased()):\\\(fileURL.lastPathComponent)"
    }


    /// Closes the app behind a session. For a game Steam started (Unported owns no process
    /// for it) the game's executable, learnt from Steam's log, is killed by name — the
    /// only handle Steam leaves us. Harmless when nothing by that name runs.
    func terminate(_ session: LaunchSession) {
        if let p = session.process, p.isRunning {
            p.terminate()
        } else if let exe = session.steamGameExecutable {
            Task.detached(priority: .userInitiated) { Self.killWineProcess(named: exe) }
        }
    }

    /// `pkill -f <exe>`: ends every Wine process whose command line names `exe`.
    private nonisolated static func killWineProcess(named exe: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", NSRegularExpression.escapedPattern(for: exe)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: - Windows installer ("Install Windows App")

    enum InstallResult { case installed(prefix: URL); case failed(String) }

    /// Runs a Windows installer (`setup.exe` / `.msi`) under Wine in its own dedicated
    /// prefix, so the program it lays down (into `C:\Program Files…`) keeps its registry
    /// and dependencies. The user drives the installer's own wizard in the Wine window;
    /// we wait for it to exit, then `installedExecutables(in:)` finds what to add. The
    /// prefix is reused by the resulting library entry (same `prefixName`), so the game
    /// launches with everything the installer set up.
    func runInstaller(_ installer: URL, env: EngineEnvironment, prefixName: String,
                      log: @escaping @MainActor (String) -> Void,
                      progress: @escaping @MainActor (Double) -> Void) async -> InstallResult {
        guard let winePath = env.winePath else { return .failed(String(localized: "Wine binary not found. Set up the engine again.")) }
        let prefixURL = AppLibrary.prefixesDir.appendingPathComponent(prefixName, isDirectory: true)
        // Computed on the main actor (buildEnvironment is MainActor-isolated).
        let environment = Self.buildEnvironment(env: env, prefix: prefixURL, compatibility: false)

        return await Task.detached(priority: .userInitiated) { () -> InstallResult in
            let needsPrefix = !FileManager.default.fileExists(
                atPath: prefixURL.appendingPathComponent("system.reg").path)
            if needsPrefix {
                await log(String(localized: "Creating the Wine prefix (first launch)…")); await progress(0.1)
                try? FileManager.default.createDirectory(at: prefixURL, withIntermediateDirectories: true)
                let code = await Self.runProcess(winePath, ["wineboot", "--init"], environment, prefixURL, log: log)
                if code != 0 { return .failed(String(localized: "Could not initialize the Wine prefix (code \(code)).")) }
            }
            // Expose the installer file to Wine via a mapped drive (no prefix hardening:
            // the installer must write into C: and may read assets next to itself).
            let dosInstaller = Self.mapFileDrive(prefix: prefixURL, fileURL: installer, letter: "y")
            await log(String(localized: "Launching the installer \(installer.lastPathComponent)… finish the Windows setup assistant.")); await progress(0.5)
            let args = installer.pathExtension.lowercased() == "msi"
                ? ["msiexec", "/i", dosInstaller]
                : [dosInstaller]
            // Installers often relaunch a child and exit nonzero — don't hard-fail on the
            // code; the prefix scan that follows is the real success signal.
            let code = await Self.runProcess(winePath, args, environment, prefixURL, log: log)
            await log(String(localized: "Installer finished (code \(code))."))
            return .installed(prefix: prefixURL)
        }.value
    }

    /// Scans a just-installed prefix for launchable executables, biggest-first (the main
    /// program is usually the largest), skipping obvious non-games (uninstallers, runtime
    /// redistributables). Returns [] if nothing usable was found.
    nonisolated static func installedExecutables(in prefix: URL) -> [URL] {
        let fm = FileManager.default
        let roots = ["drive_c/Program Files", "drive_c/Program Files (x86)"]
            .map { prefix.appendingPathComponent($0, isDirectory: true) }
        let skip = ["uninst", "unins000", "vcredist", "vc_redist", "dxsetup", "dotnet",
                    "redist", "setup", "crashpad", "crashhandler", "crashreport",
                    "webhelper", "notification_helper"]
        var found: [(url: URL, size: Int)] = []
        for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            var visited = 0
            for case let url as URL in en {
                visited += 1; if visited > 20000 { break }
                guard url.pathExtension.lowercased() == "exe" else { continue }
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                if skip.contains(where: { name.contains($0) }) { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                found.append((url, size))
            }
        }
        return found.sorted { $0.size > $1.size }.map(\.url)
    }

    /// Runs a process to completion, streaming its output to `log`. Like `runToCompletion`
    /// but driven by a plain callback (the installer flow has no `LaunchSession`).
    private nonisolated static func runProcess(_ executable: String, _ arguments: [String],
                                               _ environment: [String: String], _ currentDir: URL,
                                               log: @escaping @MainActor (String) -> Void) async -> Int32 {
        await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            p.environment = environment
            WineHost.route(p)
            p.currentDirectoryURL = currentDir
            let out = Pipe(); p.standardOutput = out; p.standardError = out
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
                let lines = s.split(separator: "\n").map(String.init)
                Task { @MainActor in lines.forEach { log($0) } }
            }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: proc.terminationStatus)
            }
            do { try p.run() } catch { cont.resume(returning: -1) }
        }
    }

    // MARK: - Environment

    static func buildEnvironment(env: EngineEnvironment, prefix: URL,
                                 compatibility: Bool) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["WINEPREFIX"] = prefix.path
        e["WINEESYNC"] = "1"
        e["WINEMSYNC"] = "1"
        e["WINEDEBUG"] = "fixme-all"
        e["MTL_HUD_ENABLED"] = "0"
        e["ROSETTA_ADVERTISE_AVX"] = "1"

        // Compatibility mode: force Wine's builtin D3D (WineD3D) instead of D3DMetal.
        // Fixes GameMaker games that crash in CheckMultisampleQualityLevels.
        if compatibility {
            e["WINEDLLOVERRIDES"] = "dxgi,d3d11,d3d10core,d3d9=b"
        }
        // DLSS translated to MetalFX (see MetalFXDLSS).
        MetalFXDLSS.environment(enabled: MetalFXDLSS.isEnabled, compatibility: compatibility)
            .forEach { e[$0] = $1 }

        // Point Wine + dyld at the D3DMetal / Wine libraries shipped in the engine folder.
        let libDirs = discoverLibDirs(env.folderURL)
        if !libDirs.isEmpty {
            let joined = libDirs.joined(separator: ":")
            e["WINEDLLPATH"] = joined
            let existing = e["DYLD_FALLBACK_LIBRARY_PATH"] ?? "/usr/local/lib:/usr/lib"
            e["DYLD_FALLBACK_LIBRARY_PATH"] = joined + ":" + existing
        }
        return e
    }

    /// Cache of resolved lib dirs per engine folder — the tree never changes between
    /// launches, so we walk it once instead of on every game start.
    private static var libDirCache: [String: [String]] = [:]

    /// Find directories inside the engine folder that contain dylibs (D3DMetal, Wine libs).
    private static func discoverLibDirs(_ folder: URL) -> [String] {
        if let cached = libDirCache[folder.path] { return cached }
        let fm = FileManager.default
        var dirs: Set<String> = []
        if let en = fm.enumerator(at: folder,
                                  includingPropertiesForKeys: nil,
                                  options: [.skipsHiddenFiles]) {
            var visited = 0
            for case let url as URL in en {
                visited += 1
                if visited > 8000 || dirs.count >= 6 { break }
                if url.pathExtension == "dylib" {
                    dirs.insert(url.deletingLastPathComponent().path)
                }
            }
        }
        let result = Array(dirs)
        libDirCache[folder.path] = result
        return result
    }

    // MARK: - Process helpers

    /// Run a short-lived helper (e.g. wineboot) and wait for it to finish.
    private static func runToCompletion(executable: String,
                                        arguments: [String],
                                        environment: [String: String],
                                        currentDir: URL,
                                        session: LaunchSession) async -> Int32 {
        await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            p.environment = environment
            WineHost.route(p)
            p.currentDirectoryURL = currentDir
            attachPipes(to: p, session: session)
            p.terminationHandler = { proc in
                cont.resume(returning: proc.terminationStatus)
            }
            do { try p.run() } catch {
                Task { @MainActor in session.appendLog(String(localized: "Error: \(error.localizedDescription)")) }
                cont.resume(returning: -1)
            }
        }
    }

    /// True if any Wine process whose command line contains `exeName` is running.
    /// Used to detect when the actual game closes in virtual-desktop mode, where
    /// the tracked wine64 (explorer host) exits first and the game runs as a
    /// separate Wine process.
    private nonisolated static func isWineProcessRunning(_ exeName: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", exeName]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return !data.isEmpty
    }

    /// Spawn the actual app; the Wine process stays alive while the app runs.
    ///
    /// `gameExeName`: pass the game's `.exe` filename in virtual-desktop mode.
    /// In that mode the tracked process is `explorer.exe` (the virtual-desktop host),
    /// not the game — the game runs as a separate Wine process. When provided, the
    /// termination handler polls until that process also exits before updating state,
    /// so the "running" indicator stays up while the user is still playing.
    private static func spawnApp(executable: String,
                                 arguments: [String],
                                 environment: [String: String],
                                 currentDir: URL,
                                 session: LaunchSession,
                                 gameExeName: String? = nil,
                                 onExit: @escaping @MainActor () -> Void) async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = environment
        WineHost.route(p)
        p.currentDirectoryURL = currentDir
        attachPipes(to: p, session: session)

        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            Task { @MainActor in
                switch session.phase {
                case .running, .launching:
                    session.phase = status == 0 ? .finished(status) : .failed(String(localized: "The process stopped (code \(status))."))
                default:
                    break
                }
                onExit()
            }
        }

        do {
            try p.run()
        } catch {
            await MainActor.run {
                session.phase = .failed(Self.spawnFailure("Wine", error))
                onExit()
            }
            return
        }

        await MainActor.run {
            session.process = p
            session.progress = 1.0
        }

        // If still alive shortly after spawn, treat the app as running.
        try? await Task.sleep(for: .seconds(3))
        await MainActor.run {
            if p.isRunning, case .launching = session.phase {
                session.phase = .running
            }
        }

        // Virtual-desktop mode: poll until the game process exits, then
        // terminate explorer.exe automatically so the user doesn't have to
        // close the desktop window manually after quitting the game.
        if let exeName = gameExeName, p.isRunning {
            while await Task.detached(operation: { Self.isWineProcessRunning(exeName) }).value {
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
            if p.isRunning { p.terminate() }
        }
    }

    /// Spawn the Steam **client**. The first `steam.exe` is a bootstrapper that
    /// updates itself, **relaunches**, and exits within seconds — that exit does NOT
    /// mean Steam closed (the real client keeps running as a separate Wine process
    /// Unported can't track). So on termination we check whether Steam is still up before
    /// choosing the phase: if it is, we show "running" instead of the misleading
    /// "The application has quit." banner the generic spawnApp would land on, and
    /// `onExit` is NOT called — the caller's Steam watcher (`isSteamClientRunning`)
    /// reports the real end. It used to be called here, which cleared the "running"
    /// state seconds after Steam started.
    private static func spawnSteamClient(executable: String,
                                         arguments: [String],
                                         environment: [String: String],
                                         currentDir: URL,
                                         session: LaunchSession,
                                         onExit: @escaping @MainActor () -> Void) async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = environment
        WineHost.route(p)
        p.currentDirectoryURL = currentDir
        attachPipes(to: p, session: session)

        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            Task { @MainActor in
                // Let Steam's relaunched process become visible to pgrep first.
                try? await Task.sleep(for: .milliseconds(700))
                let steamStillUp = await Task.detached(operation: { Self.isSteamClientRunning() }).value
                switch session.phase {
                case .running, .launching:
                    if steamStillUp {
                        session.phase = .running   // banner: "Steam is running"
                    } else {
                        session.phase = status == 0 ? .finished(status)
                                                    : .failed(String(localized: "The process stopped (code \(status))."))
                    }
                default:
                    break
                }
                if !steamStillUp { onExit() }
            }
        }

        do {
            try p.run()
        } catch {
            await MainActor.run {
                session.phase = .failed(Self.spawnFailure("Steam", error))
                onExit()
            }
            return
        }
        await MainActor.run {
            session.process = p
            session.progress = 1.0
        }
        // If still alive shortly after spawn, treat Steam as running.
        try? await Task.sleep(for: .seconds(3))
        await MainActor.run {
            if p.isRunning, case .launching = session.phase {
                session.phase = .running
            }
        }
    }

    /// True if a Windows Steam client process is alive in the Wine prefix. Steam's
    /// own bootstrapper relaunches itself, so the spawned process exiting isn't a
    /// reliable "Steam closed" signal — pgrep on the running command line is.
    /// Also the source of truth for "is Steam up?" before a game launch:
    /// `library.running` only tracks Steam started *by this app session*, while the
    /// wineserver (and Steam) can outlive a previous Unported session.
    nonisolated static func isSteamClientRunning() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "steam.exe"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return !data.isEmpty
    }

    /// Force-quit every Wine process in a game's prefix (`wineserver -k`). Fully
    /// closes a game whose window-close left a sibling process alive (e.g. the
    /// virtual-desktop `explorer` host that runs alongside the game). Safe per-game
    /// because each game has its own isolated prefix. On the shared Steam prefix it
    /// kills Steam and every Steam game with it, so only the deliberate Steam
    /// restart paths use it there — through `forceQuitSteamAndWait`, never this
    /// fire-and-forget form.
    static func forceQuitPrefix(_ prefix: URL, winePath: String) {
        Task.detached(priority: .userInitiated) {
            runWineserverKill(prefix: prefix, winePath: winePath)
        }
    }

    /// `wineserver -k` on the Steam prefix, then wait until no Steam client process
    /// is left before returning. `wineserver -k` only *asks* the server to kill its
    /// clients; the processes die a few seconds later. Relaunching before that
    /// point puts a second `steam.exe` on top of the dying one — observed 21 Sep
    /// 2026: `Steam3Master_SharedMemFile already existed - do we have two IPC
    /// servers with the same name?`, then a webhelper relaunch loop and no window.
    /// Returns false if Steam is still alive after `timeout`.
    @discardableResult
    nonisolated static func forceQuitSteamAndWait(winePath: String,
                                      timeout: TimeInterval = 20) async -> Bool {
        let prefix = await MainActor.run { SteamManager.prefixURL }
        await Task.detached(priority: .userInitiated) {
            runWineserverKill(prefix: prefix, winePath: winePath)
        }.value
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isSteamClientRunning() {
                // Measured: steam.exe is gone ~0.8 s after `wineserver -k`. The extra
                // 2 s is precautionary, so the old server has released the prefix
                // before a fresh one starts.
                try? await Task.sleep(for: .seconds(2))
                return true
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    private nonisolated static func runWineserverKill(prefix: URL, winePath: String) {
        let server = URL(fileURLWithPath: winePath).deletingLastPathComponent()
            .appendingPathComponent("wineserver")
        guard FileManager.default.fileExists(atPath: server.path) else { return }
        let p = Process()
        p.executableURL = server
        p.arguments = ["-k"]
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path
        p.environment = env
        try? p.run()
        p.waitUntilExit()
    }

    /// Spawn the thin `steam.exe -applaunch` helper and wait for it to exit. It hands
    /// the request to the already-running Steam client and exits within a second —
    /// that exit means "handed off", NOT that the game closed, so the session lands on
    /// `.handedOffToSteam` (`trackSteamGame` takes over from there). Returns false if
    /// the helper could not even be started (the session is then failed).
    private static func spawnSteamHandoff(executable: String,
                                          arguments: [String],
                                          environment: [String: String],
                                          currentDir: URL,
                                          session: LaunchSession,
                                          onExit: @escaping @MainActor () -> Void) async -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = environment
        WineHost.route(p)
        p.currentDirectoryURL = currentDir
        attachPipes(to: p, session: session)

        let exited = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            p.terminationHandler = { _ in cont.resume(returning: true) }
            do {
                try p.run()
            } catch {
                p.terminationHandler = nil
                Task { @MainActor in
                    session.phase = .failed(Self.spawnFailure("Steam", error))
                    onExit()
                }
                cont.resume(returning: false)
                return
            }
            Task { @MainActor in
                session.process = p
                session.progress = 0.8
            }
        }
        guard exited else { return false }
        await MainActor.run {
            switch session.phase {
            case .launching, .running: session.phase = .handedOffToSteam
            default: break
            }
        }
        return true
    }

    /// Failure text for a `Process.run()` error; spells out the Rosetta fix instead of
    /// the system's bare "Bad CPU type in executable".
    private nonisolated static func spawnFailure(_ what: String, _ error: Error) -> String {
        Rosetta.isBadArchitecture(error) ? Rosetta.missingMessage
                                         : String(localized: "Could not launch \(what): \(error.localizedDescription)")
    }

    private static func attachPipes(to p: Process, session: LaunchSession) {
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        for pipe in [out, err] {
            let handle = pipe.fileHandleForReading
            let stream = AsyncStream<String> { continuation in
                handle.readabilityHandler = { fh in
                    let data = fh.availableData
                    if data.isEmpty {
                        // EOF: the process closed this pipe. Detach the handler —
                        // otherwise the dispatch source keeps firing on the closed
                        // descriptor and spins a core at 100% long after the app exited.
                        fh.readabilityHandler = nil
                        continuation.finish()
                        return
                    }
                    if let s = String(data: data, encoding: .utf8) { continuation.yield(s) }
                }
            }
            Task { @MainActor in
                for await chunk in stream {
                    chunk.split(separator: "\n").forEach { session.appendLog(String($0)) }
                }
            }
        }
    }
}

/// Watches a launched native app and fires a callback when it terminates, so the
/// launcher can clear its running-state for "open with" launches (e.g. Astris).
///
/// Uses NSWorkspace's `didTerminateApplicationNotification` rather than closure-based
/// KVO on `NSRunningApplication.isTerminated`. That KVO is delivered through
/// LaunchServices' per-object notification machinery and crashes (use-after-free in
/// `-[NSRunningApplication _observeChangeInKey:withDataRef:]`, EXC_BAD_ACCESS). The
/// workspace notification center is a separate, robust delivery path.
private final class RunningAppObserver {
    private let center = NSWorkspace.shared.notificationCenter
    private var token: NSObjectProtocol?

    init(app: NSRunningApplication, onTerminate: @escaping () -> Void) {
        // The app may have already died before we got here. The notification won't
        // fire retroactively (the old KVO `.initial` option used to cover this), so
        // check up front.
        guard !app.isTerminated else { onTerminate(); return }

        let pid = app.processIdentifier
        token = center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                   object: nil, queue: .main) { [weak self] note in
            guard let terminated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  terminated.processIdentifier == pid else { return }
            onTerminate()
            // One-shot: stop listening once our app quits. PIDs get recycled, so a
            // later unrelated app inheriting `pid` and terminating must NOT re-fire
            // this. (NotificationCenter retains the block, not `self`, so the
            // session ⇄ observer cycle stays broken.)
            if let self, let token = self.token {
                self.center.removeObserver(token)
                self.token = nil
            }
        }
    }

    deinit {
        if let token { center.removeObserver(token) }  // thread-safe on NotificationCenter
    }
}
