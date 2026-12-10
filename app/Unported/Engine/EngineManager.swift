// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Observation
import CryptoKit

/// Installs the Wine + D3DMetal engine the app runs Windows games and Steam on.
///
/// The engine is built by `engine-packager` (Apple's Game Porting Toolkit on CrossOver's
/// Wine 11, see `../engine-packager/README.md`). The app installs it either from this
/// project's GitHub releases (`EngineReleases`: archive + `.sha256`, always checked) or
/// from a file the user picks — the `game-porting-toolkit-<version>.tar.xz` archive or
/// the `Game Porting Toolkit.app` bundle. Both have the layout Gcenx's builds use.
///
/// The engine lives in `~/Library/Application Support/Unported/Engine/wine` with the version
/// in `Engine/.engine_version`; the previous engine is kept as `Engine-<version>.backup`
/// (same convention as `engine-packager/install-in-app.sh`).
@MainActor
@Observable
final class EngineManager {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case verifying
        case extracting
        case installed
        case failed(String)
    }
    var phase: Phase = .idle

    var isBusy: Bool {
        switch phase {
        case .downloading, .verifying, .extracting: return true
        default: return false
        }
    }

    /// Newest engine published in the project's releases (nil: none, or offline).
    var latestRelease: EngineRelease?
    /// `latestRelease` when it is newer than the installed engine.
    var availableUpdate: EngineRelease?
    var isCheckingUpdate = false
    /// At least one online lookup has finished (found or not).
    var hasCheckedOnline = false
    /// Lookups in a row that found no engine (offline, GitHub unreachable, no release).
    var lookupFailures = 0
    /// The last lookup got an answer from GitHub (false: no connection or no answer).
    /// Tells "offline" apart from "no engine published".
    var lastLookupReachedGitHub = false

    // MARK: Locations

    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported", isDirectory: true)
    }()
    static let installDir = supportDir.appendingPathComponent("Engine", isDirectory: true)
    static let wineURL = installDir.appendingPathComponent("wine/bin/wine64")

    /// Records which engine version is installed, written on install.
    static var versionMarker: URL { installDir.appendingPathComponent(".engine_version") }

    /// The installed engine version, or nil when the marker is missing (unknown engine).
    static var installedVersion: String? {
        guard let s = try? String(contentsOf: versionMarker, encoding: .utf8) else { return nil }
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Engine versions written by old app builds that installed the **Mythic** engine
    /// (Wine 9.0 / 7.7) instead of Apple's Game Porting Toolkit. Never accepted.
    static let legacyEngineVersions: Set<String> = ["3.0.0", "2.6.1"]

    /// True when an engine with a known, non-legacy version marker is installed.
    static var isCurrentVersionInstalled: Bool {
        guard isInstalled, let v = installedVersion else { return false }
        return !legacyEngineVersions.contains(v)
    }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: wineURL.path)
    }

    static func environment() -> EngineEnvironment {
        EngineEnvironment(folderPath: installDir.path, winePath: wineURL.path, toolkitScriptPath: nil)
    }

    struct EngineError: Error { let text: String }

    // MARK: Install

    /// Installs the engine from a `engine-packager` archive (`.tar.xz`) or a
    /// `Game Porting Toolkit.app` bundle. A `<archive>.sha256` file next to the archive,
    /// when present, must match. The current engine is replaced only once the new one
    /// is fully unpacked and checked, and kept as a backup.
    func install(from source: URL, requireChecksum: Bool = false) async -> EngineEnvironment? {
        let fm = FileManager.default
        let staging = Self.supportDir.appendingPathComponent("Engine.installing", isDirectory: true)
        do {
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)

            if source.pathExtension == "app" {
                phase = .extracting
                try await Self.run("/usr/bin/ditto", [source.path,
                                    staging.appendingPathComponent("Game Porting Toolkit.app").path])
            } else {
                phase = .verifying
                try await Self.verifySidecarChecksum(of: source, required: requireChecksum)
                phase = .extracting
                try await Self.run("/usr/bin/tar", ["-xJf", source.path, "-C", staging.path])
            }

            let version = Self.bundleVersion(in: staging) ?? source.deletingPathExtension()
                .deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "game-porting-toolkit-", with: "")
            try Self.flattenAppleGPTK(in: staging)
            guard fm.isExecutableFile(atPath: staging.appendingPathComponent("wine/bin/wine64").path) else {
                throw EngineError(text: String(localized: "This file does not contain a GPTK engine (wine/bin/wine64 not found)."))
            }
            guard !Self.legacyEngineVersions.contains(version) else {
                throw EngineError(text: String(localized: "Mythic engine \(version) is not supported."))
            }
            try version.write(to: staging.appendingPathComponent(".engine_version"),
                              atomically: true, encoding: .utf8)

            // Checked again right before the swap: a game may have started during the
            // download or the unpacking, and replacing its engine under it crashes it.
            if Self.isEngineInUse() || WineRunner.isSteamClientRunning() {
                throw EngineError(text: String(localized: "Quit Steam and your Windows games before installing the engine."))
            }

            // Swap: keep the previous engine as Engine-<version>.backup (only the latest
            // one: each is about 1.2 GB). Off the main actor (removing a multi-GB tree
            // froze the UI), and if the new engine can't be moved into place the old
            // one comes back.
            let installDir = Self.installDir, supportDir = Self.supportDir
            let old = Self.installedVersion ?? "inconnu"
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                var backup: URL?
                if fm.fileExists(atPath: installDir.path) {
                    if old == version {
                        try fm.removeItem(at: installDir)
                    } else {
                        let b = supportDir.appendingPathComponent("Engine-\(old).backup", isDirectory: true)
                        try? fm.removeItem(at: b)
                        try fm.moveItem(at: installDir, to: b)
                        backup = b
                    }
                }
                do {
                    try fm.moveItem(at: staging, to: installDir)
                } catch {
                    if let backup { try? fm.moveItem(at: backup, to: installDir) }
                    throw error
                }
                let older = (try? fm.contentsOfDirectory(at: supportDir, includingPropertiesForKeys: nil)) ?? []
                for url in older where url.lastPathComponent.hasPrefix("Engine-")
                    && url.pathExtension == "backup" && url != backup {
                    try? fm.removeItem(at: url)
                }
            }.value
            phase = .installed
            return Self.environment()
        } catch {
            try? fm.removeItem(at: staging)
            let msg = (error as? EngineError)?.text ?? error.localizedDescription
            phase = .failed(msg)
            return nil
        }
    }

    /// `CFBundleShortVersionString` of the `Game Porting Toolkit.app` in `dir`
    /// (engine-packager and Gcenx both put the GPTK version there, e.g. "4.0-beta2").
    private static func bundleVersion(in dir: URL) -> String? {
        let plist = dir.appendingPathComponent("Game Porting Toolkit.app/Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let v = info["CFBundleShortVersionString"] as? String,
              !v.isEmpty, v.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
        else { return nil }
        return v
    }

    /// The archive layout is `Game Porting Toolkit.app/Contents/Resources/wine`; the
    /// app runs `Engine/wine/bin/wine64`, so lift the `wine` folder out of the bundle.
    private static func flattenAppleGPTK(in dir: URL) throws {
        let fm = FileManager.default
        let flatWine = dir.appendingPathComponent("wine", isDirectory: true)
        if fm.isExecutableFile(atPath: flatWine.appendingPathComponent("bin/wine64").path) { return }
        let nested = dir.appendingPathComponent("Game Porting Toolkit.app/Contents/Resources/wine", isDirectory: true)
        guard fm.fileExists(atPath: nested.appendingPathComponent("bin/wine64").path) else { return }
        try? fm.removeItem(at: flatWine)
        try fm.moveItem(at: nested, to: flatWine)
        // Keep the engine's licenses and source notes next to it (Engine/licenses).
        let resources = dir.appendingPathComponent("Game Porting Toolkit.app/Contents/Resources")
        let licenses = dir.appendingPathComponent("licenses", isDirectory: true)
        if fm.fileExists(atPath: resources.appendingPathComponent("licenses").path) {
            try? fm.moveItem(at: resources.appendingPathComponent("licenses"), to: licenses)
        }
        try? fm.createDirectory(at: licenses, withIntermediateDirectories: true)
        try? fm.moveItem(at: resources.appendingPathComponent("D3DMetal-License.rtf"),
                         to: licenses.appendingPathComponent("D3DMetal-License.rtf"))
        try? fm.removeItem(at: dir.appendingPathComponent("Game Porting Toolkit.app"))
    }

    /// engine-packager writes `<archive>.sha256` ("<hex>  <file>"). For a file the user
    /// picks it is optional, but when it is there the archive must match it; for a
    /// download it is required.
    private static func verifySidecarChecksum(of archive: URL, required: Bool) async throws {
        let sidecar = URL(fileURLWithPath: archive.path + ".sha256")
        guard let text = try? String(contentsOf: sidecar, encoding: .utf8),
              let expected = EngineReleases.checksum(fromSidecar: text) else {
            if required { throw EngineError(text: String(localized: "Engine digest missing or unreadable: installation refused.")) }
            return
        }
        let path = archive.path
        let hex = try await Task.detached(priority: .userInitiated) { () -> String in
            let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
        guard hex == expected else {
            throw EngineError(text: String(localized: "Corrupted archive: the digest does not match the .sha256 file."))
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = arguments
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else {
            throw EngineError(text: String(localized: "Installation failed (\(URL(fileURLWithPath: tool).lastPathComponent) code \(status))."))
        }
    }

    // MARK: Releases (download and update)

    /// Looks up the newest engine in the project's releases and whether it is an update.
    /// `minimumDuration` keeps a retry's progress visible long enough to be seen: an
    /// answer from GitHub (a 404, no release) can come back in a few milliseconds, which
    /// only makes the screen flicker.
    func refreshUpdateStatus(minimumDuration: Duration = .zero) async {
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        let start = ContinuousClock.now
        let answer = try? await withRetry { () async throws -> (Data, Int) in
            let (data, response) = try await URLSession.shared.data(from: EngineReleases.apiURL)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let elapsed = ContinuousClock.now - start
        if elapsed < minimumDuration { try? await Task.sleep(for: minimumDuration - elapsed) }
        // Leaving the page cancels the lookup: that is not a failure, keep what we knew.
        guard !Task.isCancelled else { return }
        lastLookupReachedGitHub = answer != nil
        latestRelease = answer.flatMap { $0.1 == 200 ? EngineReleases.newest(inReleasesJSON: $0.0) : nil }
        hasCheckedOnline = true
        lookupFailures = latestRelease == nil ? lookupFailures + 1 : 0
        availableUpdate = Self.isInstalled
            ? EngineReleases.update(latest: latestRelease, installed: Self.installedVersion)
            : nil
    }

    /// True while anything runs on the installed engine: its wineserver lives as long
    /// as any Windows program (Steam, a game) does, from this session or an earlier one.
    /// Games and Steam run through the WineHost bundle (`WineHost/Unported.app`, whose
    /// wineserver lives there too), tools and scripts straight from `Engine/wine`.
    static func isEngineInUse() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", NSRegularExpression.escapedPattern(for: supportDir.path)
                       + "/(Engine/wine|WineHost/Unported\\.app)/"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return !data.isEmpty
    }

    /// Downloads a published engine and its `.sha256`, then installs it (checksum
    /// required). The engine in place is kept as a backup, as for a picked file.
    func downloadAndInstall(_ release: EngineRelease) async -> EngineEnvironment? {
        guard !isBusy else { return nil }
        if Self.isEngineInUse() || WineRunner.isSteamClientRunning() {
            phase = .failed(String(localized: "Quit Steam and your Windows games before installing the engine."))
            return nil
        }
        // Archive (~240 MB) + unpacked engine (~1.2 GB) + the backup of the current one.
        let free = (try? Self.supportDir.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? nil
        if let free, free < 3_000_000_000 {
            phase = .failed(String(localized: "Not enough disk space: about 3 GB of free space is needed to install the engine."))
            return nil
        }
        let fm = FileManager.default
        let dir = Self.supportDir.appendingPathComponent("Engine.download", isDirectory: true)
        let archive = dir.appendingPathComponent(release.archiveURL.lastPathComponent)
        let sidecar = URL(fileURLWithPath: archive.path + ".sha256")
        defer { try? fm.removeItem(at: dir) }
        do {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            phase = .downloading(0)
            let (sum, response) = try await withRetry { try await URLSession.shared.data(from: release.checksumURL) }
            guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false else {
                throw EngineError(text: String(localized: "Engine digest not found on GitHub."))
            }
            try sum.write(to: sidecar)
            try await Self.download(release.archiveURL, to: archive) { [weak self] p in
                self?.phase = .downloading(p)
            }
        } catch {
            phase = .failed((error as? EngineError)?.text ?? String(localized: "Could not download the engine: \(error.localizedDescription)"))
            return nil
        }
        let env = await install(from: archive, requireChecksum: true)
        if env != nil {
            latestRelease = release
            availableUpdate = nil
        }
        return env
    }

    private static func download(_ url: URL, to dest: URL,
                                 onProgress: @escaping @MainActor (Double) -> Void) async throws {
        let (stream, continuation) = AsyncStream<EngineDownloadEvent>.makeStream()
        let delegate = EngineDownloadDelegate(destination: dest, continuation: continuation)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.downloadTask(with: url).resume()
        for await event in stream {
            switch event {
            case .progress(let p): onProgress(p)
            case .finished:        session.finishTasksAndInvalidate(); return
            case .failed(let m):   session.invalidateAndCancel(); throw EngineError(text: m)
            }
        }
        session.invalidateAndCancel()
        throw EngineError(text: String(localized: "Download interrupted."))
    }

    // MARK: Picker

    /// Lets the user pick an `engine-packager` archive or app bundle, then installs it.
    func chooseAndInstall() async -> EngineEnvironment? {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the engine built by engine-packager (game-porting-toolkit-….tar.xz or Game Porting Toolkit.app)")
        panel.prompt = String(localized: "Install")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard url.pathExtension == "app" || url.lastPathComponent.hasSuffix(".tar.xz") else {
            phase = .failed(String(localized: "Choose a .tar.xz file or a Game Porting Toolkit.app."))
            return nil
        }
        return await install(from: url)
    }
}

// MARK: - Download delegate (progress + completion via AsyncStream)

private enum EngineDownloadEvent {
    case progress(Double)
    case finished
    case failed(String)
}

private final class EngineDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let continuation: AsyncStream<EngineDownloadEvent>.Continuation
    private var lastReported = -1.0

    init(destination: URL, continuation: AsyncStream<EngineDownloadEvent>.Continuation) {
        self.destination = destination
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        // A 240 MB archive reports thousands of chunks: refresh the bar every 0.5 %.
        if p - lastReported >= 0.005 || p >= 1 {
            lastReported = p
            continuation.yield(.progress(p))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // A 404/5xx body (an HTML error page) must not be installed as the archive.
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
