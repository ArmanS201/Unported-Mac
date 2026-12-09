// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Kernel-level anti-cheat systems and how to recognise a game that ships one.
///
/// BattlEye, Easy Anti-Cheat and their kind install a Windows kernel driver
/// (`BEDaisy.sys`, `EasyAntiCheat.sys`…) through a Windows service before the game
/// starts. Wine has no kernel to load it into: the service never answers and the
/// game's anti-cheat launcher stops with "Failed to initialize BattlEye Service:
/// Driver Load Error (1053)" (War Thunder, 2026-10-20) or EAC's "Driver load failed".
/// Proton gets around this with user-mode runtimes BattlEye and Epic built for it,
/// which need a Linux Steam client: nothing of that exists for Wine on macOS.
///
/// What Unported does instead: explain the failure before Steam hits it and point to the
/// native macOS build when the Steam store has one. No bypass: running a game without
/// its anti-cheat wrapper was tried for War Thunder and dropped (2026-11-11), it locks
/// the player out of the modes that require the anti-cheat.
///
/// Foundation-only so `tests/run.sh` can exercise the detection on fake folders.
enum AntiCheat {
    enum Kind: String, CaseIterable, Sendable {
        case battlEye = "BattlEye"
        case easyAntiCheat = "Easy Anti-Cheat"
        case gameGuard = "nProtect GameGuard"
        case vanguard = "Riot Vanguard"
        case xigncode = "XIGNCODE3"
        case punkBuster = "PunkBuster"
        case denuvoAntiCheat = "Denuvo Anti-Cheat"
        case ricochet = "Ricochet"
    }

    struct Finding: Equatable, Sendable {
        let kind: Kind
        /// Paths (relative to the game folder) that gave it away, for the launch log.
        let markers: [String]
    }

    /// File or folder names (case-insensitive) that identify each system. A `*` is a
    /// wildcard on the name; a trailing `/` means a folder.
    static let signatures: [(kind: Kind, patterns: [String])] = [
        (.battlEye, ["BattlEye/", "BEService*.exe", "BEClient*.dll", "beac_*.exe", "*_BE.exe", "BEDaisy.sys"]),
        (.easyAntiCheat, ["EasyAntiCheat/", "EasyAntiCheat*.dll", "EasyAntiCheat*.exe", "eac_*.exe",
                          "start_protected_game.exe", "*_EAC.exe"]),
        (.gameGuard, ["GameGuard/", "GameGuard.des", "GameMon.des"]),
        (.vanguard, ["vgc.exe", "vgk.sys"]),
        (.xigncode, ["xigncode/", "xhunter1.sys", "x3.xem"]),
        (.punkBuster, ["pb/", "pbsvc.exe", "pbcl.dll"]),
        (.denuvoAntiCheat, ["denuvo-anti-cheat/", "denuvo_anti_cheat*"]),
        (.ricochet, ["ricochet*", "RICOCHET/"]),
    ]

    /// Looks through the game folder for the markers of a known system: two levels deep
    /// (anti-cheat files sit at the root or in their own subfolder), plus the Unreal
    /// Engine layout, where they sit next to the game binary
    /// (`<Game>/Binaries/Win64/EasyAntiCheat`, Fortnite).
    static func detect(installDir: URL) -> Finding? {
        let fm = FileManager.default
        var names: [(name: String, isDir: Bool, rel: String)] = []
        func scan(_ dir: URL, depth: Int, prefix: String) {
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles]) else { return }
            for entry in entries {
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                let rel = prefix + entry.lastPathComponent
                names.append((entry.lastPathComponent, isDir, rel))
                if isDir && shouldScan(rel: rel, depth: depth + 1) { scan(entry, depth: depth + 1, prefix: rel + "/") }
            }
        }
        scan(installDir, depth: 0, prefix: "")
        return detect(entries: names.map { ($0.name, $0.isDir, $0.rel) })
    }

    /// Whether a folder (path relative to the game folder, at `depth`) is listed: the
    /// first level, and the Unreal `Binaries` folder and its `Win*` platform folders
    /// (at the root or one level down). Nothing else, so huge data folders stay unread.
    static func shouldScan(rel: String, depth: Int) -> Bool {
        if depth <= 1 { return true }
        let parts = rel.lowercased().split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "binaries"), i <= 1 else { return false }
        let after = parts[(i + 1)...]
        return after.isEmpty || (after.count == 1 && after.first!.hasPrefix("win"))
    }

    /// Pure core of `detect(installDir:)`: `entries` are (name, isDirectory, relative path).
    static func detect(entries: [(name: String, isDir: Bool, rel: String)]) -> Finding? {
        for signature in signatures {
            var markers: [String] = []
            for pattern in signature.patterns {
                let wantsDir = pattern.hasSuffix("/")
                let p = wantsDir ? String(pattern.dropLast()) : pattern
                for e in entries where e.isDir == wantsDir && matches(e.name, pattern: p) {
                    markers.append(e.rel + (wantsDir ? "/" : ""))
                }
            }
            if !markers.isEmpty {
                return Finding(kind: signature.kind, markers: Array(Set(markers)).sorted())
            }
        }
        return nil
    }

    /// Case-insensitive glob with `*` only (prefix / suffix / infix wildcards).
    static func matches(_ name: String, pattern: String) -> Bool {
        let n = name.lowercased(), p = pattern.lowercased()
        let parts = p.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1 { return n == p }
        var rest = Substring(n)
        for (i, part) in parts.enumerated() {
            if part.isEmpty { continue }
            if i == 0 {
                guard rest.hasPrefix(part) else { return false }
                rest = rest.dropFirst(part.count)
            } else if i == parts.count - 1 {
                return rest.hasSuffix(part)
            } else {
                guard let r = rest.range(of: part) else { return false }
                rest = rest[r.upperBound...]
            }
        }
        return true
    }

    /// Text shown before a launch that would hit the driver error.
    static func explanation(for finding: Finding, gameName: String) -> String {
        "\(gameName) démarre par \(finding.kind.rawValue), un anti-cheat qui charge un pilote dans le noyau Windows. "
        + "Wine n'a pas de noyau Windows : le service ne répond jamais et le jeu s'arrête "
        + "(« Driver Load Error (1053) » pour BattlEye, « aucun module anti-triche trouvé pour cette plateforme » pour "
        + "Easy Anti-Cheat). Seul l'éditeur peut l'autoriser hors de Windows ; aucun réglage ne le contourne sur Mac."
    }
}

/// Whether the Steam store sells a native macOS build of an app — the way out for
/// an anti-cheat game: play it natively, outside Wine. Plain public store endpoint,
/// no key; nil when the store can't be reached.
enum SteamStore {
    static func hasMacVersion(appID: String, timeout: TimeInterval = 6) async -> Bool? {
        guard DownloadValidation.isValidSteamAppID(appID),
              let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appID)&filters=platforms")
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return macAvailable(inStoreJSON: data, appID: appID)
    }

    /// `{"<appid>":{"success":true,"data":{"platforms":{"windows":true,"mac":true,…}}}}`
    static func macAvailable(inStoreJSON data: Data, appID: String) -> Bool? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = root[appID] as? [String: Any],
              app["success"] as? Bool == true,
              let details = app["data"] as? [String: Any],
              let platforms = details["platforms"] as? [String: Any],
              let mac = platforms["mac"] as? Bool else { return nil }
        return mac
    }
}

/// Games installed in the native macOS Steam client. An anti-cheat game that has a
/// macOS build is played there, outside Wine: once it is installed, its Unported tile starts
/// it natively instead of explaining again why the Windows build cannot run.
enum NativeSteamLibrary {
    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
    }

    /// True when `appmanifest_<appID>.acf` exists in one of the client's library folders
    /// and Steam marks the game fully installed (`StateFlags` bit 4).
    static func isInstalled(appID: String, steamRoot: URL = defaultRoot) -> Bool {
        guard !appID.isEmpty, appID.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        for folder in libraryFolders(steamRoot: steamRoot) {
            let acf = folder.appendingPathComponent("steamapps/appmanifest_\(appID).acf")
            guard let text = try? String(contentsOf: acf, encoding: .utf8) else { continue }
            if fullyInstalled(manifest: text) { return true }
        }
        return false
    }

    /// The client's own folder plus every `"path"` declared in `libraryfolders.vdf`.
    static func libraryFolders(steamRoot: URL) -> [URL] {
        var folders = [steamRoot]
        let vdf = steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf")
        guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { return folders }
        for path in quotedValues(of: "path", in: text) where path.hasPrefix("/") && !path.contains("..") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if !folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) { folders.append(url) }
        }
        return folders
    }

    static func fullyInstalled(manifest: String) -> Bool {
        guard let flags = quotedValues(of: "StateFlags", in: manifest).first.flatMap({ Int($0) }) else { return false }
        return flags & 4 != 0
    }

    /// Values of `"key"  "value"` pairs in Valve's text KeyValues format.
    static func quotedValues(of key: String, in text: String) -> [String] {
        var values: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            // `\t"key"\t\t"value"` splits into ["\t", key, "\t\t", value, ""].
            if parts.count >= 4, parts[1].caseInsensitiveCompare(key) == .orderedSame {
                values.append(String(parts[3]).replacingOccurrences(of: "\\\\", with: "\\"))
            }
        }
        return values
    }
}
