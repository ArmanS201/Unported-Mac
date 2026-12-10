// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Describes a configured Game Porting Toolkit installation: the folder the user
/// dropped, plus the executables discovered inside it.
struct EngineEnvironment: Codable, Equatable {
    /// Root folder the user dropped (the GPTK download).
    var folderPath: String
    /// Path to the discovered `wine64` (or `wine`) binary, if any.
    var winePath: String?
    /// Path to the `gameportingtoolkit` helper script, if any.
    var toolkitScriptPath: String?

    var folderURL: URL { URL(fileURLWithPath: folderPath) }
    /// The engine is usable only while its `wine64` is still there: a Homebrew or
    /// dropped-folder engine deleted since would otherwise keep "Engine active" lit and
    /// fail every launch with a bare process error.
    var isValid: Bool { winePath.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false }

    var versionLine: String {
        if winePath != nil { return String(localized: "Wine detected · D3DMetal") }
        return String(localized: "Incomplete setup")
    }
}

enum EngineDiscovery {
    /// Known Homebrew install locations, used as a fallback when the dropped
    /// folder only contains the D3DMetal redistributable. GPTK's Wine is x86_64,
    /// so the supported install lives under the x86_64 Homebrew prefix
    /// (`/usr/local`); the arm64 prefix is checked too just in case.
    static let homebrewBinDirs = [
        "/usr/local/opt/game-porting-toolkit/bin",
        "/opt/homebrew/opt/game-porting-toolkit/bin",
    ]

    /// First Homebrew `wine64` that actually exists, if any.
    static func homebrewWine() -> String? {
        homebrewBinDirs.map { "\($0)/wine64" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// First Homebrew `gameportingtoolkit` script that exists, if any.
    static func homebrewScript() -> String? {
        homebrewBinDirs.map { "\($0)/gameportingtoolkit" }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Scan a dropped folder for the executables Unported needs. Returns nil if the
    /// folder contains no usable Wine binary (and Homebrew GPTK isn't installed).
    static func inspect(folder: URL) -> EngineEnvironment {
        var env = EngineEnvironment(folderPath: folder.path)

        let fm = FileManager.default
        let names = ["wine64", "wine"]
        let scriptNames = ["gameportingtoolkit", "gameportingtoolkit-no-hud"]

        // Bounded breadth-limited walk (GPTK trees are shallow; cap to avoid huge scans).
        if let enumerator = fm.enumerator(at: folder,
                                          includingPropertiesForKeys: [.isExecutableKey, .isRegularFileKey],
                                          options: [.skipsHiddenFiles]) {
            var visited = 0
            for case let url as URL in enumerator {
                visited += 1
                if visited > 8000 { break }
                let leaf = url.lastPathComponent
                if env.winePath == nil, names.contains(leaf), fm.isExecutableFile(atPath: url.path) {
                    env.winePath = url.path
                }
                if env.toolkitScriptPath == nil, scriptNames.contains(leaf) {
                    env.toolkitScriptPath = url.path
                }
                if env.winePath != nil && env.toolkitScriptPath != nil { break }
            }
        }

        // Fallback: Homebrew-installed Unported (x86_64 prefix preferred).
        if env.winePath == nil { env.winePath = homebrewWine() }
        if env.toolkitScriptPath == nil { env.toolkitScriptPath = homebrewScript() }

        return env
    }
}
