// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum AppCategory: String, Codable, CaseIterable {
    case game = "Jeu"
    case tool = "Outil"
}

/// How a library entry is launched. `.windows` runs the .exe directly under Wine;
/// `.console` and `.nintendoSwitch` run a ROM/disc image through an emulator.
enum GamePlatform: String, Codable, CaseIterable {
    case windows
    case console
    case nintendoSwitch

    var label: String {
        switch self {
        case .windows:        "Windows"
        case .console:        "Console"
        case .nintendoSwitch: "Nintendo Switch"
        }
    }

    /// These platforms can't run on their own: they need an emulator executable.
    var needsEmulator: Bool { self != .windows }
}

/// A Windows application the user added to their library.
struct WindowsApp: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    /// Absolute path to the launchable file on disk: a Windows `.exe`/`.msi` for
    /// `.windows`, or the ROM / disc image (`.cue`, `.nsp`, …) for emulated platforms.
    var exePath: String
    var category: AppCategory
    var addedDate: Date
    var lastUsedDate: Date?
    /// Wine prefix folder name dedicated to this app (sanitised).
    var prefixName: String

    /// Use WineD3D (builtin) instead of D3DMetal: fixes GameMaker games that crash
    /// on `CheckMultisampleQualityLevels`. Optional so older saved libraries decode.
    var useCompatibilityRenderer: Bool? = nil
    /// Run outside a Wine virtual desktop (advanced; on by default the game is
    /// contained in a single window, which avoids multi-window glitches).
    var disableVirtualDesktop: Bool? = nil
    /// Launch platform. Optional/raw-backed so older saved libraries (no key) decode.
    var platformRaw: String? = nil
    /// For emulated platforms: absolute path to the Windows emulator `.exe` that
    /// opens this game's ROM/disc under Wine.
    var emulatorPath: String? = nil

    /// Virtual-desktop resolution for this game, "WIDTHxHEIGHT" (e.g. "1920x1080").
    /// Optional so older saved libraries decode; nil → the default 1280x720.
    var virtualDesktopResolutionRaw: String? = nil
    /// Extra environment variables injected into Wine at launch (advanced; e.g.
    /// `WINEDEBUG=+d3d`). Merged over the computed environment, so it can override.
    var customEnvironment: [String: String]? = nil
    /// Show Apple's Metal performance HUD (real FPS / frame time) over the game.
    /// Optional/raw so older saved libraries decode; nil → on by default.
    var metalHUDRaw: Bool? = nil

    /// Absolute path to a user-chosen image (PNG/JPEG…) shown as this app's tile logo:
    /// Unported's own copy of it (`CustomLogo`). Overrides any auto-extracted icon (Steam capsule / Switch ROM / Windows .exe).
    /// Optional so older saved libraries decode; nil → auto-derived artwork.
    var artworkPath: String? = nil

    /// Set only for games discovered by scanning the Steam prefix. Such entries are
    /// transient (never persisted) and launch through Steam via `-applaunch <id>`
    /// instead of running an `.exe` directly.
    var steamAppID: String? = nil
    /// True for an auto-detected Steam library game.
    var isSteamGame: Bool { steamAppID != nil }
    /// Key of the last-played date of a transient tile (Steam).
    var storeUsageKey: String? { steamAppID }

    var compatibilityRenderer: Bool { useCompatibilityRenderer ?? false }
    var virtualDesktop: Bool { !(disableVirtualDesktop ?? false) }
    /// Whether to overlay Apple's Metal FPS HUD on the game. On by default.
    var metalHUD: Bool { metalHUDRaw ?? true }
    /// Effective virtual-desktop resolution, falling back to the historical default.
    var virtualDesktopResolution: String { virtualDesktopResolutionRaw ?? "1280x720" }

    /// Preset resolutions offered in the per-game settings sheet.
    static let virtualDesktopPresets = ["1280x720", "1366x768", "1920x1080", "2560x1440", "3840x2160"]
    var platform: GamePlatform { platformRaw.flatMap(GamePlatform.init(rawValue:)) ?? .windows }
    var needsEmulator: Bool { platform.needsEmulator }
    /// True when an emulated game still needs its emulator picked (or it's gone).
    var emulatorMissing: Bool {
        guard needsEmulator else { return false }
        guard let p = emulatorPath else { return true }
        return !FileManager.default.fileExists(atPath: p)
    }
    /// A native macOS emulator (a `.app` bundle or Unix binary) vs. a Windows `.exe`
    /// run under Wine. Native emulators (Dolphin, Astris…) run far faster.
    var emulatorIsNative: Bool {
        guard let p = emulatorPath else { return false }
        return (p as NSString).pathExtension.lowercased() != "exe"
    }

    init(id: UUID = UUID(),
         name: String,
         exePath: String,
         category: AppCategory = .game,
         addedDate: Date = Date(),
         lastUsedDate: Date? = nil,
         prefixName: String? = nil,
         platform: GamePlatform = .windows,
         emulatorPath: String? = nil) {
        self.id = id
        self.name = name
        self.exePath = exePath
        self.category = category
        self.addedDate = addedDate
        self.lastUsedDate = lastUsedDate
        self.prefixName = prefixName ?? WindowsApp.sanitisedPrefixName(from: name)
        self.platformRaw = platform == .windows ? nil : platform.rawValue
        self.emulatorPath = emulatorPath
    }

    var exeURL: URL { URL(fileURLWithPath: exePath) }
    var exeName: String { exeURL.lastPathComponent }

    /// For Switch games: the 16-hex title id parsed from the dumped ROM's filename
    /// (`…[0100ABCD12340000]…`), used to locate/cache its extracted icon. nil otherwise.
    var switchTitleID: String? {
        guard platform == .nintendoSwitch else { return nil }
        return AstrisLibrary.titleID(fromFilename: exeURL.lastPathComponent)
    }

    /// The prefix folder name, guaranteed safe to use as a single path component.
    /// `prefixName` is sanitised at creation, but it is also decoded straight from
    /// library.json: a hand-edited value containing `/`, `\` or `..` would let
    /// prefix operations escape the Prefixes/ folder. If that ever happens we fall
    /// back to a deterministic, id-derived name instead of trusting it.
    var safePrefixName: String {
        DownloadValidation.isSafePrefixName(prefixName)
            ? prefixName
            : "app_" + id.uuidString.prefix(8).lowercased()
    }

    // MARK: Steam games (auto-detected, transient)

    /// A library tile for a game installed inside the Windows-Steam prefix. Carries a
    /// stable, app-ID-derived UUID so running-state tracking survives re-scans.
    static func steamGame(_ game: SteamGame) -> WindowsApp {
        var app = WindowsApp(id: steamUUID(appID: game.appID),
                             name: game.name,
                             exePath: "",
                             category: .game,
                             prefixName: "steam")
        app.steamAppID = game.appID
        return app
    }

    /// Deterministic UUID built from a Steam app ID (digits packed into the last
    /// field of a fixed namespace UUID), so the same game always maps to the same id.
    static func steamUUID(appID: String) -> UUID {
        let digits = String(appID.filter(\.isNumber).suffix(12))
        let padded = String(repeating: "0", count: max(0, 12 - digits.count)) + digits
        return UUID(uuidString: "57EA0001-0000-0000-0000-\(padded)") ?? UUID()
    }

    // MARK: Astris (Switch) library games (auto-detected, transient)

    /// A library tile for a Switch ROM found in the user's Astris library. Transient
    /// (re-scanned, never persisted), launched through the existing Switch path: with
    /// no `emulatorPath` set it auto-routes to the managed/native Astris via "open with".
    static func astrisGame(_ game: AstrisGame) -> WindowsApp {
        WindowsApp(id: astrisUUID(path: game.path),
                   name: game.name,
                   exePath: game.path,
                   category: .game,
                   platform: .nintendoSwitch)
    }

    /// Stable UUID derived from the ROM's path (FNV-1a, two passes for the two halves),
    /// so the same game always maps to the same id across re-scans: keeping running
    /// state and "Recent" attribution consistent.
    static func astrisUUID(path: String) -> UUID {
        func fnv(_ bytes: [UInt8]) -> UInt64 {
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for b in bytes { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
            return h
        }
        let fwd = Array(path.utf8)
        let hi = String(format: "%016llx", fnv(fwd))
        let lo = String(format: "%016llx", fnv(fwd.reversed()))
        let s = "\(hi.prefix(8))-\(hi.dropFirst(8).prefix(4))-\(hi.dropFirst(12))-\(lo.prefix(4))-\(lo.dropFirst(4))"
        return UUID(uuidString: s) ?? UUID()
    }

    /// True if the executable carries macOS's quarantine flag (downloaded from the
    /// internet). Used to warn before running untrusted binaries.
    var isFromInternet: Bool {
        let vals = try? exeURL.resourceValues(forKeys: [.quarantinePropertiesKey])
        return vals?.quarantineProperties != nil
    }

    /// Two-letter glyph used by the squircle icon (matches the design's `ini`).
    var initials: String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        if let first = words.first {
            if words.count >= 2, let second = words.dropFirst().first {
                return String(first.prefix(1) + second.prefix(1)).uppercased()
            }
            return String(first.prefix(2)).uppercased()
        }
        return "EX"
    }

    /// Shared formatters: allocating these per render (once per tile) is wasteful.
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    /// Human-readable file size, or nil when it can't be read (so we don't show "–").
    var sizeString: String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: exePath),
              let bytes = attrs[.size] as? Int64, bytes > 0 else { return nil }
        return Self.byteFormatter.string(fromByteCount: bytes)
    }

    var lastUsedString: String {
        guard let d = lastUsedDate else { return String(localized: "Never launched") }
        let s = Self.relativeFormatter.localizedString(for: d, relativeTo: Date())
        return s.isEmpty ? s : s.prefix(1).uppercased() + s.dropFirst()
    }

    /// Tile subtitle: size + last-used joined by "·", omitting the size when unknown.
    var subtitle: String {
        if let size = sizeString { return "\(size) · \(lastUsedString)" }
        return lastUsedString
    }

    static func sanitisedPrefixName(from name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let cleaned = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleaned).lowercased()
    }

    // MARK: Supported file types

    /// Native Windows executables, run directly under Wine.
    static let windowsExtensions: Set<String> = ["exe", "msi"]
    /// Disc images / ROMs for home & handheld consoles (PS1 `.cue`, GameCube, etc.).
    static let consoleExtensions: Set<String> = [
        "cue", "bin", "iso", "chd", "pbp", "img", "mdf", "ccd",   // disc-based (PS1…)
        "m3u", "toc",                                             // multi-disc / track list (PS1)
        "gcm", "rvz", "wbfs",                                      // GameCube / Wii
        "nds", "gba", "gb", "gbc", "n64", "z64", "v64",           // handhelds / N64
        "nes", "fds", "unf", "sfc", "smc",                        // Nintendo carts
        "gen", "md", "smd", "sms", "gg", "sg",                    // Sega (Genesis/SMS/GG/SG-1000)
        "pce",                                                    // PC Engine / TurboGrafx
        "a26", "lnx",                                             // Atari 2600 / Lynx
        "ws", "wsc", "ngp", "ngc", "vb",                          // WonderSwan / Neo Geo Pocket / Virtual Boy
    ]
    /// Nintendo Switch dumps.
    static let nintendoSwitchExtensions: Set<String> = ["nsp", "xci", "nca", "nro", "nso"]

    /// Every extension the library can ingest.
    static var supportedExtensions: Set<String> {
        windowsExtensions.union(consoleExtensions).union(nintendoSwitchExtensions)
    }

    /// Map a file extension to the platform that can launch it.
    static func platform(forExtension ext: String) -> GamePlatform {
        let e = ext.lowercased()
        if nintendoSwitchExtensions.contains(e) { return .nintendoSwitch }
        if consoleExtensions.contains(e) { return .console }
        return .windows
    }
}
