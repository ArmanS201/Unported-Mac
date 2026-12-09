// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Importing an existing save from another emulator into a retro game's slot.
///
/// EmulatorRunner keeps two files per ROM under
/// `~/Library/Application Support/Unported/Saves/<core>/<rom-basename>.{srm,state}`
/// (see EmulatorRunner's save-RAM / save-state sections). Importing is therefore
/// just "put the user's file at the right path under the right name" — the work
/// here is figuring out *which* of the two slots a foreign file belongs in, and
/// unwrapping the container formats other frontends use.
@MainActor
enum RetroSaveImport {

    /// Which of the two per-ROM slots an incoming file maps to.
    enum Kind {
        /// Battery-backed cartridge memory — the save the *game* writes when you
        /// pick "Save" in its own menu. A raw SRAM dump, so it transfers between
        /// emulators reliably.
        case saveRAM
        /// Full machine snapshot. Serialized by the specific core that made it,
        /// so a state from another emulator is very likely to be rejected. We
        /// still import it (some frontends share libretro cores) but warn.
        case saveState

        var label: String {
            switch self {
            case .saveRAM:   "sauvegarde du jeu"
            case .saveState: "sauvegarde instantanée (save-state)"
            }
        }
    }

    /// Extensions we treat as raw save RAM. Covers the common per-system names:
    /// .srm (libretro/RetroArch), .sav (mGBA, VBA, most standalone emulators),
    /// .fla/.eep/.mpk (N64 flash / EEPROM / controller pak), .sra, .bsv, .rtc.
    static let saveRAMExtensions: Set<String> =
        ["srm", "sav", "sa1", "sra", "fla", "eep", "mpk", "bsv", "rtc", "dsv", "gci", "mcr"]

    /// Extensions we treat as machine snapshots. OpenEmu's `.oesavestate` is a
    /// *bundle* (a directory) — handled specially in `payload(of:)`. RetroArch
    /// numbers its slots `.state1`, `.state2`, … hence the prefix match.
    static let saveStateExtensions: Set<String> =
        ["state", "oesavestate", "ss0", "ss1", "st0", "st1", "sgm", "gqs", "m64", "ncs"]

    enum ImportError: LocalizedError {
        case notRetroGame
        case unknownCore(String)
        case unrecognizedFormat(String)
        case emptyPayload
        case gameRunning

        var errorDescription: String? {
            switch self {
            case .notRetroGame:
                "Cette entrée n'est pas un jeu rétro émulé."
            case .unknownCore(let ext):
                "Aucun cœur d'émulation ne gère l'extension « .\(ext) » de cette ROM."
            case .unrecognizedFormat(let ext):
                "Format de sauvegarde non reconnu (« .\(ext) »). "
                + "Formats acceptés : .srm, .sav, .state, .oesavestate…"
            case .emptyPayload:
                "Le fichier de sauvegarde est vide ou illisible."
            case .gameRunning:
                "Arrête d'abord le jeu : il réécrit sa sauvegarde en quittant, "
                + "ce qui écraserait l'import."
            }
        }
    }

    /// Where a given game's two save slots live. Mirrors EmulatorRunner's paths —
    /// if those move, this must move with them.
    struct Slots {
        let core: LibretroCoreSpec
        let directory: URL
        let saveRAM: URL
        let saveState: URL
    }

    static func slots(for app: WindowsApp) throws -> Slots {
        guard app.platform == .console else { throw ImportError.notRetroGame }
        let romExt = app.exeURL.pathExtension
        guard let core = EmulatorCoreManager.core(forExtension: romExt) else {
            throw ImportError.unknownCore(romExt.lowercased())
        }
        let dir = EmulatorCoreManager.savesDir.appendingPathComponent(core.id, isDirectory: true)
        let base = app.exeURL.deletingPathExtension().lastPathComponent
        return Slots(core: core,
                     directory: dir,
                     saveRAM: dir.appendingPathComponent("\(base).srm"),
                     saveState: dir.appendingPathComponent("\(base).state"))
    }

    /// Classify a dropped/picked file by extension. Returns nil for anything we
    /// don't recognise, so the caller can refuse rather than write garbage into
    /// a slot the core will choke on.
    static func classify(_ url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if saveRAMExtensions.contains(ext) { return .saveRAM }
        if saveStateExtensions.contains(ext) { return .saveState }
        // RetroArch multi-slot states: .state1 … .state9, and .state.auto.
        if ext.hasPrefix("state") { return .saveState }
        if url.lastPathComponent.lowercased().hasSuffix(".state.auto") { return .saveState }
        return nil
    }

    /// The actual save bytes inside a picked file.
    ///
    /// Most emulators write a plain file. OpenEmu writes a `.oesavestate` bundle:
    /// a directory holding `Info.plist`, a screenshot, and the core's raw state
    /// under a name like `State` or `<something>.state`. We pull the largest
    /// non-metadata, non-image file out of it, which is that raw state.
    static func payload(of url: URL) throws -> Data {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)

        guard isDir.boolValue else {
            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                throw ImportError.emptyPayload
            }
            return data
        }

        let skippedNames = ["info.plist", ".ds_store"]
        let skippedExts = ["plist", "png", "jpg", "jpeg", "json", "txt"]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []

        let candidates = entries.filter { entry in
            let name = entry.lastPathComponent.lowercased()
            return !skippedNames.contains(name)
                && !skippedExts.contains(entry.pathExtension.lowercased())
        }
        // The state blob is by far the biggest thing in the bundle.
        let best = candidates.max { a, b in
            let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sa < sb
        }
        guard let best, let data = try? Data(contentsOf: best), !data.isEmpty else {
            throw ImportError.emptyPayload
        }
        return data
    }

    struct Outcome {
        let kind: Kind
        let destination: URL
        /// Path of the backup we took of the previous save, if there was one.
        let backup: URL?
        /// True when the imported file is a machine snapshot, which may well be
        /// refused by our core because another emulator serialized it.
        var mayBeIncompatible: Bool { kind == .saveState }
    }

    /// Copy `source` into this game's matching slot, preserving whatever was
    /// there as a timestamped `.bak` so a bad import is never destructive.
    ///
    /// Refuses while the game runs: EmulatorRunner rewrites the .srm on stop and
    /// would silently overwrite what we just imported.
    @discardableResult
    static func importSave(from source: URL,
                           into app: WindowsApp,
                           isRunning: Bool) throws -> Outcome {
        guard !isRunning else { throw ImportError.gameRunning }
        guard let kind = classify(source) else {
            throw ImportError.unrecognizedFormat(source.pathExtension.lowercased())
        }
        let slots = try slots(for: app)
        let data = try payload(of: source)

        try FileManager.default.createDirectory(at: slots.directory,
                                                withIntermediateDirectories: true)
        let destination = kind == .saveRAM ? slots.saveRAM : slots.saveState

        var backup: URL?
        if FileManager.default.fileExists(atPath: destination.path) {
            let stamp = Self.stampFormatter.string(from: Date())
            let url = destination.appendingPathExtension("\(stamp).bak")
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: destination, to: url)
            backup = url
        }
        try data.write(to: destination, options: .atomic)
        return Outcome(kind: kind, destination: destination, backup: backup)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}
