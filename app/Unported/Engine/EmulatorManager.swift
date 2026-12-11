// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Observation
import CryptoKit

/// A built-in, native macOS emulator that Unported can download and run automatically,
/// so console/retro games work out of the box with no manual setup.
struct BuiltInEmulator: Identifiable, Equatable {
    let id: String
    let name: String
    /// Human label of the systems it covers (shown in the UI).
    let systemsLabel: String
    /// ROM/disc extensions this emulator opens.
    let extensions: Set<String>
    enum Archive { case zip, dmg, tarGz }
    let archive: Archive
    /// Static download URL (some emulators resolve a dynamic URL instead: see resolveDownloadURL).
    let downloadURL: URL
    enum Launch: Equatable {
        /// Run the inner binary with these argv; the "{ROM}" token is replaced by the ROM path.
        case process([String])
        /// Hand the ROM to the app via LaunchServices ("open with").
        case openWith
    }
    let launch: Launch
    /// `.app` name on disk, used to detect an existing install in /Applications.
    let appName: String
    /// Candidate bundle identifiers, used to detect an existing install via LaunchServices.
    let bundleIDs: [String]
}

/// Downloads and manages built-in native macOS emulators (Dolphin, Astris). Console
/// games run out of the box: the right emulator is fetched on first use, then the ROM
/// is launched natively: no Wine, no manual configuration. Retro systems and now PS1
/// (NES/SNES/GB/Mega Drive/…/Atari Lynx, PlayStation) are handled in-app by libretro
/// cores instead (see EmulatorCoreManager), so no third-party app is needed for them.
@MainActor
@Observable
final class EmulatorManager {
    static let shared = EmulatorManager()

    enum Phase: Equatable {
        case idle
        case downloading(Double)   // 0…1
        case extracting
        case ready
        case failed(String)
    }
    var phase: Phase = .idle

    var lastError: String? {
        if case .failed(let m) = phase { return m }
        return nil
    }

    /// A newer Astris than the managed copy installed, if GitHub advertises one.
    /// Set by `refreshAstrisUpdateStatus()`; drives the Updates pane's Astris card.
    var availableAstrisUpdate: AstrisRelease?
    /// True while a GitHub release check for Astris is in flight.
    var isCheckingAstrisUpdate = false

    /// A newer Dolphin beta than the managed copy installed, if the update API
    /// advertises a different revision (e.g. "2603a"). Set by `refreshDolphinUpdateStatus()`.
    var availableDolphinUpdate: String?
    /// True while a Dolphin update check is in flight.
    var isCheckingDolphinUpdate = false

    /// Which emulator a managed install/update is currently driving, so the Updates
    /// pane can attribute the shared `phase` (download/extract/error) to the right
    /// card. Astris and Dolphin share one `phase`; without this a Dolphin download or
    /// failure would bleed onto the Astris card. Set at the start of an update; left
    /// set on failure (so the error stays on the right card) and cleared on success.
    var busyEmulatorID: String?

    /// The upstream version resolved for an emulator during URL resolution (Astris
    /// tracks GitHub release tags), written to disk after a successful install so the
    /// Updates pane can later detect a newer release.
    private var lastResolvedVersion: [String: String] = [:]

    // MARK: Catalogue

    // DuckStation was removed: PS1 is now handled in-app by the PCSX-ReARMed libretro
    // core (software, HLE BIOS; see EmulatorCoreManager), so no third-party PS1 app
    // is needed. Only disc-based consoles with no usable software core remain here.

    static let dolphin = BuiltInEmulator(
        id: "dolphin", name: "Dolphin", systemsLabel: "GameCube / Wii",
        extensions: ["iso", "rvz", "wbfs", "gcm", "gcz", "ciso", "wad", "dol", "elf"],
        archive: .dmg,
        // Fallback build; the latest beta is resolved dynamically in resolveDownloadURL.
        downloadURL: URL(string: "https://dl.dolphin-emu.org/releases/2603a/dolphin-2603a-universal.dmg")!,
        // Unported owns this engine the way it owns Astris: the user launches a game and
        // plays: they never see "Dolphin the app". -b exits Dolphin when the game
        // stops; the -C overrides apply per launch (they map to Dolphin.ini sections)
        // without touching the user's own Dolphin config: render fullscreen, into the
        // main window (no extra floating render window), and skip the stop-confirmation
        // dialog so quitting is immediate. argv only: no shell, preserving the
        // no-command-injection property.
        launch: .process(["-b", "-e", "{ROM}",
                          "-C", "Dolphin.Display.Fullscreen=True",
                          "-C", "Dolphin.Display.RenderToMain=True",
                          "-C", "Dolphin.Interface.ConfirmStop=False"]),
        appName: "Dolphin.app",
        bundleIDs: ["org.dolphin-emu.dolphin"])

    // OpenEmu was removed: every retro format it covered is now handled by a built-in
    // libretro core that renders inside Unported (no third-party app). Atari Lynx, the one
    // format only OpenEmu used to cover, is now the `handy` core (see EmulatorCoreManager).

    /// Astris: Nintendo Switch, a Ryujinx fork tuned for Apple Silicon (M-series).
    /// Apple-Silicon-only, macOS 14+, distributed as a `.dmg` on GitHub. Switch
    /// games require the user's own keys/firmware (dumped from their console);
    /// Astris is sandboxed and surfaces a key/firmware setup assistant on first
    /// run: Unported never fetches or bundles them. The pinned URL is a fallback;
    /// resolveDownloadURL fetches the latest `.dmg` via the GitHub releases API.
    /// Launched via "open with" (LaunchServices) so the sandbox grants Astris
    /// read access to the ROM and sets up its container correctly.
    static let astris = BuiltInEmulator(
        id: "astris", name: "Astris", systemsLabel: "Nintendo Switch",
        extensions: ["nsp", "xci", "nca", "nro", "nso"],
        archive: .dmg,
        downloadURL: URL(string: "https://github.com/V380-Ori/Astris.Binaries/releases/download/astris-1.0.12/Astris-1.0.12%2B1f3919be0.dmg")!,
        launch: .openWith,
        appName: "Astris.app",
        bundleIDs: ["V380-Ori.Astris"])

    static let builtIns: [BuiltInEmulator] = [dolphin, astris]

    static func emulator(forExtension ext: String) -> BuiltInEmulator? {
        let e = ext.lowercased()
        return builtIns.first { $0.extensions.contains(e) }
    }
    static func emulator(for app: WindowsApp) -> BuiltInEmulator? {
        emulator(forExtension: (app.exePath as NSString).pathExtension)
    }
    /// True when a game's format is handled by one of the built-in native emulators
    /// (disc formats → Dolphin, Switch dumps → Astris; PS1/retro use libretro cores).
    static func canAutoEmulate(_ app: WindowsApp) -> Bool {
        app.needsEmulator && emulator(for: app) != nil
    }

    // MARK: Locations

    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported", isDirectory: true)
    }()
    static let emulatorsDir = supportDir.appendingPathComponent("Emulators", isDirectory: true)

    static func installDir(for emu: BuiltInEmulator) -> URL {
        emulatorsDir.appendingPathComponent(emu.id, isDirectory: true)
    }
    /// Our managed copy of an emulator (downloaded by Unported), if present.
    static func managedApp(for emu: BuiltInEmulator) -> URL? {
        let dir = installDir(for: emu)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return nil }
        return entries.first { $0.pathExtension.lowercased() == "app" }
    }

    /// An existing native install of this emulator already on the Mac (in /Applications,
    /// ~/Applications, or known to LaunchServices). Preferred over downloading our own.
    ///
    /// IMPORTANT: a LaunchServices lookup by bundle id also returns Unported's *own* managed
    /// copy once it has been launched (it gets registered like any app), so a naive hit
    /// would make our managed emulator masquerade as a user-owned install, which silently
    /// disabled update detection (the Updates pane treats a "native" copy as the user's to
    /// update). We therefore ignore any hit that lives inside our managed Emulators folder.
    static func nativeApp(for emu: BuiltInEmulator) -> URL? {
        let managedRoot = emulatorsDir.standardizedFileURL.path
        for id in emu.bundleIDs {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
               !u.standardizedFileURL.path.hasPrefix(managedRoot) {
                return u
            }
        }
        let paths = ["/Applications/\(emu.appName)",
                     (NSHomeDirectory() as NSString).appendingPathComponent("Applications/\(emu.appName)")]
        return paths.map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The emulator's `.app` to use: an existing install on the Mac if there is one,
    /// otherwise our managed copy. Nil when nothing is installed yet.
    static func resolvedApp(for emu: BuiltInEmulator) -> URL? {
        nativeApp(for: emu) ?? managedApp(for: emu)
    }
    static func isAvailable(_ emu: BuiltInEmulator) -> Bool { resolvedApp(for: emu) != nil }

    /// The copy in use is the one Unported downloaded (not the user's own install),
    /// so Unported may remove it.
    static func canRemove(_ emu: BuiltInEmulator) -> Bool {
        nativeApp(for: emu) == nil && managedApp(for: emu) != nil
    }

    /// Deletes the copy Unported downloaded, with its integrity pin and version record.
    /// The emulator's own data (keys, firmware, saves, in its own folder) is kept, and a
    /// copy the user installed is never touched. Refused while it runs. Returns true on
    /// success; `phase` holds the reason on failure.
    func removeManaged(_ emu: BuiltInEmulator) async -> Bool {
        busyEmulatorID = emu.id
        guard Self.canRemove(emu) else {
            phase = .failed(String(localized: "\(emu.name) was not installed by Unported: remove it from your Applications folder."))
            return false
        }
        let running = emu.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        guard running.isEmpty else {
            phase = .failed(String(localized: "Quit \(emu.name) before removing it."))
            return false
        }
        let dir = Self.installDir(for: emu)
        do {
            try await Task.detached(priority: .userInitiated) { try FileManager.default.removeItem(at: dir) }.value
        } catch {
            phase = .failed(String(localized: "\(emu.name) could not be removed: \(error.localizedDescription)"))
            return false
        }
        var pins = Self.loadPins()
        pins[emu.id] = nil
        Self.savePins(pins)
        var versions = Self.loadVersions()
        versions[emu.id] = nil
        if let data = try? JSONEncoder().encode(versions) { try? data.write(to: Self.versionsURL, options: .atomic) }
        if emu.id == Self.astris.id { availableAstrisUpdate = nil }
        phase = .idle
        busyEmulatorID = nil
        return true
    }

    private struct EmuError: Error { let text: String }

    // MARK: Integrity (SHA-256 trust-on-first-use)
    //
    // A downloaded emulator is native code we execute. We strip its quarantine
    // flag to avoid Gatekeeper prompts, which also removes Gatekeeper's tamper
    // check: so we re-anchor trust on the bundle's main executable hash:
    // recorded on first install, then verified on every later launch. Most of
    // these builds roll (Dolphin per-revision, Astris per-build), so a fixed pin
    // isn't workable; TOFU still catches post-install tampering/corruption.
    // (Native installs in /Applications are skipped: Gatekeeper covers those.)

    private static var pinsURL: URL { supportDir.appendingPathComponent("emulator_pins.json") }

    private static func loadPins() -> [String: String] {
        guard let data = try? Data(contentsOf: pinsURL),
              let pins = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return pins
    }
    private static func savePins(_ pins: [String: String]) {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(pins) {
            try? data.write(to: pinsURL, options: .atomic)
        }
    }

    /// SHA-256 of the app bundle's main executable (the code that actually runs),
    /// computed off the main actor. Hashing the whole bundle would be far heavier.
    private func sha256OfExecutable(_ app: URL) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let exe = Bundle(url: app)?.executableURL,
                  let data = try? Data(contentsOf: exe, options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Record (overwrite) the integrity pin for a freshly downloaded copy. These
    /// builds roll, so a new download legitimately has a new hash: we trust the
    /// just-downloaded bytes and pin them as the new baseline.
    private func recordPin(_ emu: BuiltInEmulator, app: URL) async throws {
        guard let hash = await sha256OfExecutable(app) else {
            throw EmuError(text: String(localized: "Could not verify the integrity of \(emu.name)."))
        }
        var pins = Self.loadPins()
        pins[emu.id] = hash
        Self.savePins(pins)
    }

    /// Verify an already-installed managed copy still matches its recorded pin.
    /// A copy installed before pinning existed has no pin yet → record it (TOFU).
    private func verifyOrPin(_ emu: BuiltInEmulator, app: URL) async throws {
        guard let hash = await sha256OfExecutable(app) else {
            throw EmuError(text: String(localized: "Could not verify the integrity of \(emu.name)."))
        }
        var pins = Self.loadPins()
        if let known = pins[emu.id] {
            guard hash == known else {
                throw EmuError(text: String(localized: "\(emu.name): the binary has changed since it was installed (security). Delete the emulator to reinstall it cleanly."))
            }
        } else {
            pins[emu.id] = hash          // trust on first use
            Self.savePins(pins)
        }
    }

    // MARK: Install

    /// Ensures an emulator is installed (downloading on first use) and returns its
    /// `.app` URL, or nil on failure (`phase` holds the reason).
    func ensure(_ emu: BuiltInEmulator, progress: @escaping @Sendable (Double) -> Void) async -> URL? {
        // An existing native install on the Mac is the user's own software and
        // already vetted by Gatekeeper: use it as-is.
        if let native = Self.nativeApp(for: emu) { phase = .ready; return native }
        // Attribute the shared `phase` to this emulator for the verify/install work
        // below, so the Updates pane / AstrisView show the progress (or error) on the
        // right card, and never on a card left stale by an earlier failed update.
        busyEmulatorID = emu.id
        // A copy WE downloaded: verify it hasn't changed since install (we stripped
        // its quarantine, so re-anchor trust on its bytes) before running it.
        if let managed = Self.managedApp(for: emu) {
            do {
                try await verifyOrPin(emu, app: managed)
                phase = .ready
                busyEmulatorID = nil
                return managed
            } catch {
                // Leave busyEmulatorID set so the failure stays attributed to this card.
                phase = .failed((error as? EmuError)?.text ?? error.localizedDescription)
                return nil
            }
        }
        do {
            let app = try await performInstall(emu, progress: progress)
            phase = .ready
            busyEmulatorID = nil
            return app
        } catch {
            // Leave busyEmulatorID set so the failure stays attributed to this card.
            phase = .failed((error as? EmuError)?.text ?? error.localizedDescription)
            return nil
        }
    }

    /// Downloads, extracts, signature-gates, pins and de-quarantines an emulator,
    /// returning its `.app`. Always performs a fresh download (the install dir is
    /// replaced), so it serves both first install and "update to latest". Throws on
    /// failure; the caller sets the final phase.
    private func performInstall(_ emu: BuiltInEmulator,
                                progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        phase = .downloading(0)
        guard let url = await resolveDownloadURL(for: emu) else {
            throw EmuError(text: String(localized: "Download URL not found for \(emu.name)."))
        }
        let ext: String
        switch emu.archive {
        case .dmg:   ext = "dmg"
        case .zip:   ext = "zip"
        case .tarGz: ext = "tar.gz"
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(emu.id)-\(UUID().uuidString).\(ext)")
        try await download(from: url, to: tmp) { p in
            self.phase = .downloading(p)
            progress(p)
        }
        defer { try? FileManager.default.removeItem(at: tmp) }

        phase = .extracting
        switch emu.archive {
        case .zip:   try await extractZip(tmp, to: Self.installDir(for: emu))
        case .dmg:   try await extractDMG(tmp, to: Self.installDir(for: emu))
        case .tarGz: try await extractTarGz(tmp, to: Self.installDir(for: emu))
        }

        guard let app = Self.managedApp(for: emu) else {
            throw EmuError(text: String(localized: "\(emu.name) not found after extraction."))
        }
        // Graduated code-signature gate before we drop Gatekeeper's quarantine:
        // refuse only a *tampered* signature; allow signed-not-notarized and
        // unsigned community builds (TOFU below still guards later tampering).
        let verdict = await CodeSigning.verifyApp(at: app)
        if verdict.shouldRefuse {
            throw EmuError(text: String(localized: "\(emu.name): invalid code signature (the binary may have been tampered with). Installation refused (security)."))
        }
        if verdict != .notarized {
            NSLog("EmulatorManager: \(emu.name) not notarized (\(verdict)), allowed; integrity tracked by SHA-256 digest.")
        }
        // Record the integrity pin BEFORE stripping quarantine, so subsequent
        // launches can detect any post-install tampering of the binary.
        try await recordPin(emu, app: app)
        await dequarantine(app)
        // Persist the upstream version we just installed (Astris ↔ GitHub release
        // tag), so the Updates pane can compare it against newer releases.
        if let version = lastResolvedVersion[emu.id] {
            Self.writeVersion(version, for: emu.id)
        }
        return app
    }

    // MARK: Steps

    /// Some emulators publish rolling builds; resolve the freshest URL per source,
    /// falling back to the spec's pinned URL when the API can't be reached.
    private func resolveDownloadURL(for emu: BuiltInEmulator) async -> URL? {
        // Falling back to the pinned URL installs an unknown version: never let a
        // previous resolution be recorded as the one installed.
        lastResolvedVersion[emu.id] = nil
        switch emu.id {
        case "dolphin":
            // Dolphin publishes per-revision builds; ask its update API for the latest beta.
            if let (data, _) = try? await withRetry({
                   try await URLSession.shared.data(from: URL(string: "https://dolphin-emu.org/update/latest/beta")!)
               }),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rev = obj["shortrev"] as? String,
               Self.isValidDolphinRev(rev),   // don't interpolate an untrusted field into a path unchecked
               let url = URL(string: "https://dl.dolphin-emu.org/releases/\(rev)/dolphin-\(rev)-universal.dmg") {
                lastResolvedVersion[emu.id] = rev   // record the rev we install, for later update checks
                return url
            }
            return emu.downloadURL

        case "astris":
            // Astris publishes per-build .dmg releases on GitHub; resolve the latest
            // release's .dmg and remember its version for the Updates pane.
            if let release = await latestAstrisRelease() {
                lastResolvedVersion[emu.id] = release.version
                return release.dmgURL
            }
            return emu.downloadURL

        default:
            return emu.downloadURL
        }
    }

    /// Validate an untrusted Dolphin revision before splicing it into a URL.
    /// Delegates to the pure, unit-tested `DownloadValidation` (see app/tests).
    private static func isValidDolphinRev(_ rev: String) -> Bool {
        DownloadValidation.isValidDolphinRev(rev)
    }

    private func download(from url: URL, to dest: URL,
                          onProgress: @escaping @MainActor (Double) -> Void) async throws {
        let (stream, continuation) = AsyncStream<DownloadEvent>.makeStream()
        let delegate = DownloadDelegate(destination: dest, continuation: continuation)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.downloadTask(with: url).resume()

        for await event in stream {
            switch event {
            case .progress(let p): onProgress(p)
            case .finished:        session.finishTasksAndInvalidate(); return
            case .failed(let m):   session.invalidateAndCancel(); throw EmuError(text: m)
            }
        }
        // The stream ends without an event only when this task was cancelled.
        session.invalidateAndCancel()
        throw EmuError(text: String(localized: "Download interrupted."))
    }

    private func extractZip(_ archive: URL, to dir: URL) async throws {
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archivePath = archive.path, dirPath = dir.path
        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")  // preserves bundle symlinks
            p.arguments = ["-x", "-k", archivePath, dirPath]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else { throw EmuError(text: String(localized: "Extraction failed (ditto code \(status)).")) }
    }

    /// Extract a `.app.tar.gz` (Ryubing's macOS artifact). tar preserves the
    /// bundle's internal symlinks, so the .app stays runnable.
    private func extractTarGz(_ archive: URL, to dir: URL) async throws {
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archivePath = archive.path, dirPath = dir.path
        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = ["-xzf", archivePath, "-C", dirPath]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else { throw EmuError(text: String(localized: "Extraction failed (tar code \(status)).")) }
    }

    private func extractDMG(_ dmg: URL, to dir: URL) async throws {
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dmgPath = dmg.path, dirPath = dir.path
        let mountPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("unported-mnt-\(UUID().uuidString)").path
        let status = await Task.detached(priority: .userInitiated) { () -> Int32 in
            func run(_ args: [String]) -> Int32 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                p.arguments = args
                do { try p.run() } catch { return -1 }
                p.waitUntilExit()
                return p.terminationStatus
            }
            let attach = run(["attach", "-nobrowse", "-quiet", "-mountpoint", mountPath, dmgPath])
            guard attach == 0 else { return attach }
            defer { _ = run(["detach", "-quiet", mountPath]) }

            let fm = FileManager.default
            let entries = (try? fm.contentsOfDirectory(atPath: mountPath)) ?? []
            for e in entries where (e as NSString).pathExtension.lowercased() == "app" {
                let src = (mountPath as NSString).appendingPathComponent(e)
                let dst = (dirPath as NSString).appendingPathComponent(e)
                let cp = Process()
                cp.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                cp.arguments = [src, dst]
                do { try cp.run() } catch { return -1 }
                cp.waitUntilExit()
            }
            return 0
        }.value
        guard status == 0 else { throw EmuError(text: String(localized: "Could not mount the dmg (code \(status)).")) }
    }

    /// Strip the quarantine flag so a freshly-downloaded emulator opens without prompts.
    private func dequarantine(_ app: URL) async {
        let path = app.path
        _ = try? await Task.detached(priority: .utility) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            p.arguments = ["-dr", "com.apple.quarantine", path]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
    }

    // MARK: Version tracking

    private static var versionsURL: URL { supportDir.appendingPathComponent("emulator_versions.json") }

    private static func loadVersions() -> [String: String] {
        guard let data = try? Data(contentsOf: versionsURL),
              let v = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return v
    }
    private static func writeVersion(_ version: String, for id: String) {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        var versions = loadVersions()
        versions[id] = version
        if let data = try? JSONEncoder().encode(versions) {
            try? data.write(to: versionsURL, options: .atomic)
        }
    }
    /// The upstream version of the managed copy we installed, if recorded.
    static func installedVersion(for id: String) -> String? { loadVersions()[id] }

    // MARK: Updates (Astris ↔ GitHub releases)

    /// Resolves the latest Astris release on GitHub: its version (parsed from the
    /// release tag, e.g. `astris-1.0.12` → `1.0.12`) and the `.dmg` download URL.
    func latestAstrisRelease() async -> AstrisRelease? {
        guard let (data, _) = try? await withRetry({
                  try await URLSession.shared.data(from: URL(string: "https://api.github.com/repos/V380-Ori/Astris.Binaries/releases/latest")!)
              }),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = obj["assets"] as? [[String: Any]] else { return nil }
        let version = Self.versionFromTag(obj["tag_name"] as? String ?? "")
        guard !version.isEmpty else { return nil }
        for asset in assets {
            if let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
               let u = asset["browser_download_url"] as? String, let url = URL(string: u) {
                return AstrisRelease(version: version, dmgURL: url)
            }
        }
        return nil
    }

    /// Strips a release-tag prefix to a comparable dotted version: `astris-1.0.12`
    /// or `v1.0.12` → `1.0.12`; otherwise returns the tag unchanged.
    static func versionFromTag(_ tag: String) -> String {
        if let r = tag.range(of: "astris-") { return String(tag[r.upperBound...]) }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    /// Refreshes `availableAstrisUpdate` for the copy Unported manages. A user's own
    /// Astris in /Applications is theirs to update (Gatekeeper-covered), so it's
    /// skipped. If we manage a copy but never recorded its version (installed before
    /// tracking existed), we surface the latest so an update re-pins a known version.
    func refreshAstrisUpdateStatus() async {
        isCheckingAstrisUpdate = true
        defer { isCheckingAstrisUpdate = false }
        guard Self.nativeApp(for: Self.astris) == nil,
              Self.managedApp(for: Self.astris) != nil,
              let latest = await latestAstrisRelease() else {
            availableAstrisUpdate = nil
            return
        }
        guard let installed = Self.installedVersion(for: Self.astris.id) else {
            availableAstrisUpdate = latest
            return
        }
        availableAstrisUpdate = SemVer.compare(latest.version, installed) == .orderedDescending ? latest : nil
    }

    /// Downloads and installs the latest Astris over the managed copy (fresh download,
    /// re-pinned, version recorded). Returns the new `.app`, or nil on failure.
    @discardableResult
    func updateAstris() async -> URL? {
        busyEmulatorID = Self.astris.id
        do {
            let app = try await performInstall(Self.astris) { _ in }
            availableAstrisUpdate = nil
            phase = .ready
            busyEmulatorID = nil
            return app
        } catch {
            // Leave busyEmulatorID set so the failure stays attributed to the Astris card.
            phase = .failed((error as? EmuError)?.text ?? error.localizedDescription)
            return nil
        }
    }

    // MARK: Updates (Dolphin ↔ update API)

    /// The latest Dolphin beta revision (e.g. "2603a") from the update API, validated.
    func latestDolphinRev() async -> String? {
        guard let (data, _) = try? await withRetry({
                  try await URLSession.shared.data(from: URL(string: "https://dolphin-emu.org/update/latest/beta")!)
              }),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rev = obj["shortrev"] as? String,
              Self.isValidDolphinRev(rev) else { return nil }
        return rev
    }

    /// Refreshes `availableDolphinUpdate` for the copy Unported manages. A user's own
    /// Dolphin in /Applications is theirs to update (Gatekeeper-covered), so it's
    /// skipped. Dolphin revisions aren't semver, so "newer" means "a different
    /// revision than the one recorded at install"; a copy installed before tracking
    /// existed (or via the pinned fallback when the API was down) has none → we offer
    /// the latest once so an update re-pins a known revision.
    func refreshDolphinUpdateStatus() async {
        isCheckingDolphinUpdate = true
        defer { isCheckingDolphinUpdate = false }
        guard Self.nativeApp(for: Self.dolphin) == nil,
              Self.managedApp(for: Self.dolphin) != nil,
              let latest = await latestDolphinRev() else {
            availableDolphinUpdate = nil
            return
        }
        guard let installed = Self.installedVersion(for: Self.dolphin.id) else {
            availableDolphinUpdate = latest
            return
        }
        availableDolphinUpdate = latest != installed ? latest : nil
    }

    /// Downloads and installs the latest Dolphin beta over the managed copy (fresh
    /// download, re-pinned, revision recorded). Returns the new `.app`, or nil.
    @discardableResult
    func updateDolphin() async -> URL? {
        busyEmulatorID = Self.dolphin.id
        do {
            let app = try await performInstall(Self.dolphin) { _ in }
            availableDolphinUpdate = nil
            phase = .ready
            busyEmulatorID = nil
            return app
        } catch {
            // Leave busyEmulatorID set so the failure stays attributed to the Dolphin card.
            phase = .failed((error as? EmuError)?.text ?? error.localizedDescription)
            return nil
        }
    }
}

/// A resolved Astris release from GitHub (version + `.dmg` URL).
struct AstrisRelease: Equatable, Identifiable {
    let version: String
    let dmgURL: URL
    var id: String { version }
}

// MARK: - Download delegate (progress + completion via AsyncStream)

private enum DownloadEvent {
    case progress(Double)
    case finished
    case failed(String)
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let continuation: AsyncStream<DownloadEvent>.Continuation

    init(destination: URL, continuation: AsyncStream<DownloadEvent>.Continuation) {
        self.destination = destination
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            continuation.yield(.progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // A 404/5xx body (an HTML error page) must not be installed as the file.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            continuation.yield(.failed(String(localized: "Download refused (HTTP \(http.statusCode)).")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation.yield(.finished)
        } catch {
            continuation.yield(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation.yield(.failed(error.localizedDescription)) }
        continuation.finish()
    }
}
