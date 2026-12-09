// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Observation

/// Provides Switch game icons to the library tiles, extracting them from the ROMs on
/// demand (see `SwitchIconExtractor`) and caching the JPEGs on disk so it's a one-time
/// cost per game. `@Observable`: tiles read `image(forTitleID:)` and re-render as each
/// icon lands. Extraction runs off the main actor; nothing here blocks rendering.
@MainActor
@Observable
final class SwitchIconStore {
    static let shared = SwitchIconStore()

    /// titleID → decoded icon, once available (memory + on-disk cache backed).
    private(set) var images: [String: NSImage] = [:]
    private var inFlight: Set<String> = []
    private var keys: SwitchIconExtractor.Keys?
    private var keysLoaded = false

    static var cacheDir: URL {
        EmulatorManager.supportDir.appendingPathComponent("SwitchIcons", isDirectory: true)
    }
    private static func cacheURL(_ titleID: String) -> URL {
        cacheDir.appendingPathComponent("\(titleID).jpg")
    }

    /// The icon for a Switch title, if already loaded. Reading this in a view body
    /// establishes observation, so the tile updates when `prefetch` publishes it.
    func image(forTitleID id: String?) -> NSImage? {
        guard let id else { return nil }
        return images[id]
    }

    /// Ensures each game's icon is available: from memory, then the on-disk cache, then
    /// by extracting it from the ROM (off-main) and publishing it. Idempotent and cheap
    /// to call on every appear — already-known and in-flight titles are skipped.
    func prefetch(_ games: [(titleID: String, romPath: String)]) {
        // Resolve work on the main actor first (memory + disk cache), collect the misses.
        var toExtract: [(String, String)] = []
        for g in games {
            let id = g.titleID
            if images[id] != nil || inFlight.contains(id) { continue }
            if let img = NSImage(contentsOf: Self.cacheURL(id)) { images[id] = img; continue }
            inFlight.insert(id)
            toExtract.append((id, g.romPath))
        }
        guard !toExtract.isEmpty, let keys = loadedKeys() else {
            // No keys (no Astris / no prod.keys): drop the in-flight marks we just set.
            for (id, _) in toExtract { inFlight.remove(id) }
            return
        }
        Task { [weak self] in
            for (id, romPath) in toExtract {
                // One ROM at a time: gentle on the disk, and tiles fill in progressively.
                let data = await Task.detached(priority: .utility) {
                    SwitchIconExtractor.extractIcon(romPath: romPath, keys: keys)
                }.value
                guard let self else { return }
                if let data {
                    try? FileManager.default.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
                    try? data.write(to: Self.cacheURL(id), options: .atomic)
                    if let img = NSImage(data: data) { self.images[id] = img }
                }
                self.inFlight.remove(id)
            }
        }
    }

    /// Loads & memoizes the user's keys once (Astris's `prod.keys`).
    private func loadedKeys() -> SwitchIconExtractor.Keys? {
        if keysLoaded { return keys }
        keysLoaded = true
        if let url = AstrisLibrary.prodKeysURL() {
            keys = SwitchIconExtractor.Keys.load(from: url)
        }
        return keys
    }
}
