// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One Switch game discovered in Astris's own library (a ROM file in one of the
/// folders the user added to Astris).
struct AstrisGame: Equatable {
    /// Absolute path to the ROM (`.xci`, `.nsp`, …).
    let path: String
    /// Cleaned-up display name (the title-id / version cruft stripped from the filename).
    let name: String
}

/// Reads the games in the user's **Astris** library, so Unported can surface them as tiles
/// (mirrors the Steam integration). Astris is a sandboxed Ryujinx fork: the folders it
/// scans for ROMs are stored as security-scoped bookmarks in its private preferences,
/// keyed by the folder URL. Unported isn't sandboxed, so it can read those folder paths
/// straight from the plist and scan them itself — without resolving Astris's bookmarks
/// (which are scoped to Astris's sandbox and unusable from here anyway).
///
/// This is best-effort and treats Astris's pref format as fragile: any missing key,
/// format change or unreadable folder degrades gracefully to "no games".
enum AstrisLibrary {
    /// Astris's sandbox preferences plist (`…/Containers/<bundleid>/Data/Library/
    /// Preferences/<bundleid>.plist`). The bundle id matches `EmulatorManager.astris`.
    private static let bundleID = "V380-Ori.Astris"
    private static var prefsURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Containers/\(bundleID)/Data/Library/Preferences/\(bundleID).plist")
    }

    /// All Switch ROMs found across the folders Astris is configured to scan.
    /// Pure file I/O + string work — safe to call off the main actor.
    static func installedGames() -> [AstrisGame] {
        var games: [AstrisGame] = []
        var seen = Set<String>()
        for folder in gameFolders() {
            for rom in switchROMs(in: folder) where seen.insert(rom.path).inserted {
                games.append(rom)
            }
        }
        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The folders Astris scans for games: the keys of its `LibraryBookmarks` dict,
    /// which are `file://` URL strings (the bookmark *values* are sandbox-scoped blobs
    /// we don't need). Reads the plist directly — NOT via `UserDefaults`, whose cfprefsd
    /// cache wouldn't reflect Astris's latest writes.
    private static func gameFolders() -> [URL] {
        guard let data = try? Data(contentsOf: prefsURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bookmarks = plist["LibraryBookmarks"] as? [String: Any] else { return [] }
        return bookmarks.keys.compactMap { key in
            // The key is a percent-encoded file URL; `URL(string:)` decodes it so spaces
            // and accents in the path survive intact.
            guard let url = URL(string: key), url.isFileURL else { return nil }
            return url
        }
    }

    /// Switch ROMs directly in `folder` and its subfolders (bounded), de-quarantine-free
    /// listing — we only read paths, never execute anything here.
    private static func switchROMs(in folder: URL) -> [AstrisGame] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir) else { return [] }

        // A bookmark can point at a single ROM file rather than a folder.
        if !isDir.boolValue {
            return isSwitchROM(folder) ? [game(from: folder)] : []
        }

        guard let en = fm.enumerator(at: folder,
                                     includingPropertiesForKeys: [.isRegularFileKey],
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [AstrisGame] = []
        var visited = 0
        for case let url as URL in en {
            visited += 1
            if visited > 20_000 { break }   // guard against a pathological tree
            if en.level > 4 { en.skipDescendants() }
            if isSwitchROM(url) { out.append(game(from: url)) }
        }
        return out
    }

    private static func isSwitchROM(_ url: URL) -> Bool {
        WindowsApp.nintendoSwitchExtensions.contains(url.pathExtension.lowercased())
    }

    private static func game(from url: URL) -> AstrisGame {
        AstrisGame(path: url.path, name: cleanName(url.lastPathComponent))
    }

    // MARK: Ryujinx data dir + keys (for icon extraction)

    /// The Ryujinx base directory Astris uses (holds `system/prod.keys`). Astris stores
    /// it as a security-scoped bookmark (`RyujinxBaseDirBookmark`) when the user picked a
    /// custom location, else the default lives in its container. Unported isn't sandboxed, so
    /// resolving the bookmark yields a usable path even though the scope isn't ours.
    static func ryujinxBaseDir() -> URL? {
        if let data = try? Data(contentsOf: prefsURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let bm = plist["RyujinxBaseDirBookmark"] as? Data {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: bm, options: [], relativeTo: nil,
                                      bookmarkDataIsStale: &stale) { return url }
            }
        }
        // Fallbacks: Astris's container default, then a plain Ryujinx install.
        let home = FileManager.default.homeDirectoryForCurrentUser
        for candidate in [
            home.appendingPathComponent("Library/Containers/\(bundleID)/Data/Library/Application Support/Ryujinx"),
            home.appendingPathComponent("Library/Application Support/Ryujinx"),
        ] where FileManager.default.fileExists(atPath: candidate.appendingPathComponent("system/prod.keys").path) {
            return candidate
        }
        return nil
    }

    /// Location of `prod.keys`, or nil if not found.
    static func prodKeysURL() -> URL? {
        guard let base = ryujinxBaseDir() else { return nil }
        let url = base.appendingPathComponent("system/prod.keys")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The 16-hex Switch title id embedded in a dumped ROM's filename, e.g.
    /// `My Game [0100ABCD12340000][v0].xci` → `0100abcd12340000` (lowercased). nil if absent.
    static func titleID(fromFilename filename: String) -> String? {
        let chars = Array(filename)
        var i = 0
        while i < chars.count {
            if chars[i] == "[" {
                var j = i + 1; var hexCount = 0
                while j < chars.count, chars[j].isHexDigit { hexCount += 1; j += 1 }
                if hexCount == 16, j < chars.count, chars[j] == "]" {
                    return String(chars[(i+1)..<j]).lowercased()
                }
                i = j
            } else { i += 1 }
        }
        return nil
    }

    /// Turns a dumped-ROM filename into a readable title: cut everything from the first
    /// " [" (title id / version tags), then drop a trailing version like "1.2.0".
    /// e.g. "My Game 1.2.0 [0100ABCD12340000][v0].xci" → "My Game".
    static func cleanName(_ filename: String) -> String {
        var base = (filename as NSString).deletingPathExtension
        if let r = base.range(of: " [") { base = String(base[..<r.lowerBound]) }
        base = base.trimmingCharacters(in: .whitespaces)
        let parts = base.split(separator: " ")
        if let last = parts.last, last.contains("."),
           last.allSatisfy({ $0.isNumber || $0 == "." }) {
            base = parts.dropLast().joined(separator: " ")
        }
        return base.isEmpty ? (filename as NSString).deletingPathExtension : base
    }
}
