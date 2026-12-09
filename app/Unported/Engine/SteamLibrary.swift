// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A game installed inside the Windows-Steam prefix, discovered by scanning Steam's
/// own metadata (`appmanifest_*.acf` + `libraryfolders.vdf`). Surfaced automatically
/// as a launchable tile in Unported. **Never persisted** — Steam owns install state, so
/// we re-scan instead of caching (a saved entry goes stale the moment the user
/// uninstalls inside Steam).
struct SteamGame: Identifiable, Hashable {
    let appID: String
    let name: String
    var id: String { appID }
}

/// Reads Steam's own on-disk metadata to discover installed games. Pure file reads,
/// no Steam process required.
enum SteamLibrary {

    /// App IDs that are Steam tooling / redistributables, not user-facing games.
    private static let blocklist: Set<String> = [
        "228980",   // Steamworks Common Redistributables
        "1070560",  // Steam Linux Runtime 1.0 (Scout)
        "1391110",  // Steam Linux Runtime 2.0 (Soldier)
        "1493710",  // Proton Experimental
        "1580130",  // Steam Linux Runtime 3.0 (Sniper)
        "1826330",  // Steamworks SDK Redist
        "2180100",  // Proton Hotfix
    ]

    /// All games installed in the Windows-Steam prefix, sorted by name.
    static func installedGames(steamPrefix: URL) -> [SteamGame] {
        let steamapps = steamPrefix
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps", isDirectory: true)
        let fm = FileManager.default
        var games: [SteamGame] = []
        var seen = Set<String>()

        for root in libraryRoots(steamapps: steamapps, prefix: steamPrefix) {
            guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for acf in entries where acf.lastPathComponent.hasPrefix("appmanifest_") && acf.pathExtension == "acf" {
                guard let text = try? String(contentsOf: acf, encoding: .utf8) else { continue }
                let kv = VDF.parse(text)
                guard let state = kv["AppState"] as? [String: Any],
                      let appID = state["appid"] as? String,
                      DownloadValidation.isValidSteamAppID(appID),
                      let name = (state["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty,
                      !blocklist.contains(appID),
                      !seen.contains(appID) else { continue }
                seen.insert(appID)
                games.append(SteamGame(appID: appID, name: name))
            }
        }
        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Host folder a game is installed in (`<library>/steamapps/common/<installdir>`),
    /// or nil if its manifest or folder can't be found.
    static func installDir(appID: String, steamPrefix: URL) -> URL? {
        guard DownloadValidation.isValidSteamAppID(appID) else { return nil }
        let steamapps = steamPrefix
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps", isDirectory: true)
        for root in libraryRoots(steamapps: steamapps, prefix: steamPrefix) {
            let acf = root.appendingPathComponent("appmanifest_\(appID).acf")
            guard let text = try? String(contentsOf: acf, encoding: .utf8),
                  let state = VDF.parse(text)["AppState"] as? [String: Any],
                  let folder = state["installdir"] as? String,
                  !folder.isEmpty, !folder.contains(".."), !folder.contains("/") else { continue }
            let dir = root.appendingPathComponent("common", isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.path) { return dir }
        }
        return nil
    }

    /// Every `steamapps` folder (default + extra library folders declared in
    /// `libraryfolders.vdf`), resolved to host URLs inside the prefix.
    private static func libraryRoots(steamapps: URL, prefix: URL) -> [URL] {
        var roots = [steamapps]
        let vdf = steamapps.appendingPathComponent("libraryfolders.vdf")
        guard let text = try? String(contentsOf: vdf, encoding: .utf8),
              let folders = VDF.parse(text)["libraryfolders"] as? [String: Any] else { return roots }
        for (_, value) in folders {
            guard let dict = value as? [String: Any], let winPath = dict["path"] as? String,
                  // A tampered libraryfolders.vdf could point `path` outside the
                  // prefix with `..`; reject traversal so we only ever scan inside it.
                  !winPath.contains("..") else { continue }
            let host = hostURL(forWindowsPath: winPath, prefix: prefix)
                .appendingPathComponent("steamapps", isDirectory: true)
            if !roots.contains(host) { roots.append(host) }
        }
        return roots
    }

    /// Map a Windows path (e.g. `C:\Program Files (x86)\Steam`) to its host URL inside
    /// the Wine prefix (`<prefix>/drive_c/Program Files (x86)/Steam`).
    private static func hostURL(forWindowsPath path: String, prefix: URL) -> URL {
        var p = path
        var drive = "c"
        if p.count >= 2, Array(p)[1] == ":" {
            drive = String(p.first!).lowercased()
            p = String(p.dropFirst(2))
        }
        let rel = p.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return prefix.appendingPathComponent("drive_\(drive)", isDirectory: true)
            .appendingPathComponent(rel, isDirectory: true)
    }
}

/// Minimal recursive parser for Valve's KeyValues text format (used by both `.vdf`
/// and `.acf` files). Values are either `String` or a nested `[String: Any]`.
enum VDF {
    static func parse(_ text: String) -> [String: Any] {
        let chars = Array(text)
        var i = 0

        func skipWhitespaceAndComments() {
            while i < chars.count {
                let c = chars[i]
                if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                    while i < chars.count && chars[i] != "\n" { i += 1 }
                } else if c.isWhitespace {
                    i += 1
                } else { break }
            }
        }

        func readToken() -> String? {
            skipWhitespaceAndComments()
            guard i < chars.count else { return nil }
            let c = chars[i]
            if c == "\"" {
                i += 1
                var s = ""
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count { i += 1 }
                    s.append(chars[i]); i += 1
                }
                i += 1 // consume closing quote
                return s
            }
            if c == "{" || c == "}" { i += 1; return String(c) }
            var s = ""
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "{", chars[i] != "}" {
                s.append(chars[i]); i += 1
            }
            return s
        }

        // Cap nesting so a malformed or malicious file with runaway `{` can't
        // recurse the parser into a stack overflow. Real Valve KeyValues files
        // nest only a handful of levels deep.
        let maxDepth = 100
        func parseObject(depth: Int) -> [String: Any] {
            var obj: [String: Any] = [:]
            while let key = readToken() {
                if key == "}" { break }
                guard let next = readToken() else { break }
                if next == "{" {
                    obj[key] = depth < maxDepth ? parseObject(depth: depth + 1) : [String: Any]()
                } else {
                    obj[key] = next
                }
            }
            return obj
        }

        var root: [String: Any] = [:]
        while let key = readToken() {
            if key == "}" { continue }
            guard let next = readToken() else { break }
            if next == "{" {
                root[key] = parseObject(depth: 1)
            } else {
                root[key] = next
            }
        }
        return root
    }
}
