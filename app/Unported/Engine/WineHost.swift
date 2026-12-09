// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Makes every Wine process count as Unported for macOS (Temps d'écran, limits and their
/// extensions), instead of one unknown app per `.exe`.
///
/// Why: macOS (Screen Time included) identifies an app by the bundle its executable
/// sits in. Wine's loader is a bare binary, so each Wine process was an app of its
/// own, named after its `.exe` (`steam.exe`, `steamwebhelper.exe`, the game…): a time
/// extension granted to Unported never covered Steam or the games. The CrossOver ntdll
/// even re-execs every child through a hard link named after the `.exe` in
/// `$TMPDIR/winetemp-…/` whenever `WINEDLLPATH` is set. An Info.plist embedded in the
/// binary doesn't help: macOS ignores it for an x86_64 (Rosetta) process.
///
/// How: a small bundle `WineHost/Unported.app` carrying Unported's own identifier holds the
/// engine's loader `wine` and its `ntdll.so` as **hard links** in `Contents/MacOS`,
/// every other file as a symlink to the engine. Wine is run from there:
/// - ntdll locates itself with `realpath`, and a hard link's real path is its own, so
///   ntdll's directory is `Contents/MacOS` and every child it starts (`exec` of
///   `<ntdll dir>/wine`) stays in the bundle;
/// - that directory doesn't end in `/x86_64-unix`, so ntdll treats it as the flat dll
///   dir: the symlinks `x86_64-windows`, `x86_64-unix`, `i386-windows` there, and
///   `bin`, `share`, `external`… at the bundle root, give it the same relative paths
///   as in the engine (`../../bin`, `../../share/wine`, `../../external`);
/// - `WINEDLLPATH` is dropped, which turns the `winetemp` re-exec off (it only lists
///   dylib folders, never DLLs).
/// Verified on GPTK 4.0-beta3 (CrossOver 26.3): one `ntdll.so` mapped per process,
/// children identified as the bundle, Screen Time treating it as Unported.
///
/// Any failure (hard links impossible, unexpected engine layout) leaves the launch
/// unchanged: Wine then runs as before, as separate apps.
enum WineHost {
    /// Files of the engine's unix folder that must be hard links (see above).
    static let hardLinked = ["wine", "ntdll.so"]

    /// `~/Library/Application Support/Unported/WineHost/Unported.app`: next to the engine
    /// (`EngineManager.supportDir`, main-actor bound), on the same volume as hard
    /// links require.
    static var defaultBundleURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Unported/WineHost/Unported.app", isDirectory: true)
    }

    static var unportedIdentifier: String { Bundle.main.bundleIdentifier ?? "io.github.armans201.unported" }

    /// The engine root (`…/wine`) of a Wine launcher `…/wine/bin/wine64` (or `wine`),
    /// nil when the path isn't one or the engine lacks the files the host needs.
    static func engineRoot(forLauncher path: String) -> URL? {
        let launcher = URL(fileURLWithPath: path)
        guard ["wine64", "wine"].contains(launcher.lastPathComponent),
              launcher.deletingLastPathComponent().lastPathComponent == "bin" else { return nil }
        let root = launcher.deletingLastPathComponent().deletingLastPathComponent()
        let unix = unixDir(root)
        let fm = FileManager.default
        guard hardLinked.allSatisfy({ fm.fileExists(atPath: unix.appendingPathComponent($0).path) })
        else { return nil }
        return root
    }

    static func unixDir(_ root: URL) -> URL { root.appendingPathComponent("lib/wine/x86_64-unix") }

    /// Before `p.run()`: if `p` starts the engine's Wine launcher, start the host
    /// bundle's loader instead (same arguments) and drop `WINEDLLPATH`.
    static func route(_ p: Process, bundle: URL = defaultBundleURL,
                      identifier: String = unportedIdentifier,
                      usageDescriptions: [String: String] = unportedUsageDescriptions) {
        guard let path = p.executableURL?.path, let root = engineRoot(forLauncher: path),
              let loader = loader(forEngine: root, bundle: bundle, identifier: identifier,
                                  usageDescriptions: usageDescriptions) else { return }
        p.executableURL = loader
        if var env = p.environment {
            env["WINEDLLPATH"] = nil
            p.environment = env
        } else {
            var env = ProcessInfo.processInfo.environment
            env["WINEDLLPATH"] = nil
            p.environment = env
        }
    }

    private static let lock = NSLock()

    /// The host loader for this engine, (re)building the bundle when it is missing or
    /// stale (engine replaced, different engine, other identifier). Nil on failure.
    static func loader(forEngine root: URL, bundle: URL = defaultBundleURL,
                       identifier: String = unportedIdentifier,
                       usageDescriptions: [String: String] = unportedUsageDescriptions) -> URL? {
        lock.lock(); defer { lock.unlock() }
        if isCurrent(bundle: bundle, engine: root, identifier: identifier, usageDescriptions: usageDescriptions) {
            return loaderURL(in: bundle)
        }
        return build(bundle: bundle, engine: root, identifier: identifier, usageDescriptions: usageDescriptions)
            ? loaderURL(in: bundle) : nil
    }

    static func loaderURL(in bundle: URL) -> URL {
        bundle.appendingPathComponent("Contents/MacOS/wine")
    }

    /// Up to date: hard links on the engine's current files, symlinks to this
    /// engine, and exactly the expected Info.plist (identifier, privacy descriptions).
    static func isCurrent(bundle: URL, engine root: URL, identifier: String,
                          usageDescriptions: [String: String] = unportedUsageDescriptions) -> Bool {
        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        let unix = unixDir(root)
        for name in hardLinked {
            guard let a = inode(macOS.appendingPathComponent(name)),
                  let b = inode(unix.appendingPathComponent(name)), a == b else { return false }
        }
        // Compared resolved: the stored target may be spelled `/private/var/…`.
        guard let target = try? FileManager.default.destinationOfSymbolicLink(
                  atPath: macOS.appendingPathComponent("x86_64-unix").path),
              URL(fileURLWithPath: target).resolvingSymlinksInPath().path
                == unix.resolvingSymlinksInPath().path else { return false }
        guard let data = try? infoPlist(identifier: identifier, usageDescriptions: usageDescriptions),
              let expected = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary,
              let plist = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        else { return false }
        return plist == expected
    }

    private static func inode(_ url: URL) -> UInt64? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return UInt64(st.st_ino)
    }

    /// Build the bundle next to its final place, then swap it in. A Wine process
    /// still running from the old one keeps its open files.
    static func build(bundle: URL, engine root: URL, identifier: String,
                      usageDescriptions: [String: String] = unportedUsageDescriptions) -> Bool {
        let fm = FileManager.default
        let parent = bundle.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".\(bundle.lastPathComponent).new")
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let contents = staging.appendingPathComponent("Contents")
            let macOS = contents.appendingPathComponent("MacOS")
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            try infoPlist(identifier: identifier, usageDescriptions: usageDescriptions)
                .write(to: contents.appendingPathComponent("Info.plist"))

            let unix = unixDir(root)
            for name in hardLinked {
                // Hard links only: a copy or a symlink would put ntdll's real path
                // back in the engine (and map ntdll.so twice).
                guard link(unix.appendingPathComponent(name).path,
                           macOS.appendingPathComponent(name).path) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            // Flat dll dir: the unix modules, then the arch folders.
            let wineLib = root.appendingPathComponent("lib/wine")
            for item in try fm.contentsOfDirectory(at: unix, includingPropertiesForKeys: nil)
            where !hardLinked.contains(item.lastPathComponent) {
                try fm.createSymbolicLink(at: macOS.appendingPathComponent(item.lastPathComponent),
                                          withDestinationURL: item)
            }
            for item in try fm.contentsOfDirectory(at: wineLib, includingPropertiesForKeys: nil) {
                let dest = macOS.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) {
                    try fm.createSymbolicLink(at: dest, withDestinationURL: item)
                }
            }
            // Bundle root = the engine's `lib` (`../../` of the dll dir), plus `bin`
            // and `share` (wineserver, wine.inf, nls).
            let lib = root.appendingPathComponent("lib")
            for item in try fm.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil)
            where item.lastPathComponent != "wine" {
                try fm.createSymbolicLink(at: staging.appendingPathComponent(item.lastPathComponent),
                                          withDestinationURL: item)
            }
            for name in ["bin", "share"] {
                let src = root.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) {
                    try fm.createSymbolicLink(at: staging.appendingPathComponent(name), withDestinationURL: src)
                }
            }
            try? fm.removeItem(at: bundle)
            try fm.moveItem(at: staging, to: bundle)
            return true
        } catch {
            try? fm.removeItem(at: staging)
            return false
        }
    }

    /// Unported's privacy descriptions (`NS…UsageDescription`, e.g. the microphone). The
    /// host is a bundle of its own for macOS, so privacy (TCC) asks *it*, not Unported:
    /// without the description, the request fails as a crash that Wine survives with
    /// the calling thread blocked forever. Steam asks for the microphone at startup
    /// (audio device scan), which froze it before its window (2026-12-05).
    static var unportedUsageDescriptions: [String: String] {
        (Bundle.main.infoDictionary ?? [:]).reduce(into: [:]) { out, item in
            if item.key.hasPrefix("NS"), item.key.hasSuffix("UsageDescription"),
               let text = item.value as? String { out[item.key] = text }
        }
    }

    /// Unported's identifier, a version below any real Unported build (so LaunchServices
    /// never prefers this bundle when Unported is opened by identifier), Unported's privacy
    /// descriptions, and the keys of the plist Wine embeds in its loader.
    static func infoPlist(identifier: String, usageDescriptions: [String: String] = [:]) throws -> Data {
        var dict: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": "Unported",
            "CFBundleDisplayName": "Unported",
            "CFBundleExecutable": "wine",
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": "0",
            "CFBundleVersion": "0",
            "CFBundleAllowMixedLocalizations": true,
            "NSPrincipalClass": "WineApplication",
            "NSHighResolutionCapable": true,
            "LSUIElement": true,
        ]
        dict.merge(usageDescriptions) { _, description in description }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
}
