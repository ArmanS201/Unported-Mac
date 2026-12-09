// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Observation
import CryptoKit

/// Provides Windows game/app icons to the library tiles by extracting them from the
/// `.exe` on demand (see `WindowsIconExtractor`) and caching the PNGs on disk, so it's a
/// one-time cost per executable. Mirrors `SwitchIconStore`: `@Observable`, tiles read
/// `image(forExePath:)` and re-render as each icon lands; extraction runs off the main
/// actor and never blocks rendering. Executables with no embedded icon are remembered as
/// misses so we don't re-probe them on every scroll.
@MainActor
@Observable
final class WindowsIconStore {
    static let shared = WindowsIconStore()

    /// exePath → decoded icon, once available (memory + on-disk cache backed).
    private(set) var images: [String: NSImage] = [:]
    private var inFlight: Set<String> = []
    private var misses: Set<String> = []

    static var cacheDir: URL {
        EmulatorManager.supportDir.appendingPathComponent("WindowsIcons", isDirectory: true)
    }
    /// Cache file keyed by a hash of the path (paths contain `/`, spaces, accents).
    private static func cacheURL(_ exePath: String) -> URL {
        let hash = SHA256.hash(data: Data(exePath.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hash).png")
    }

    /// The icon for an executable, if already loaded. Reading this in a view body
    /// establishes observation, so the tile updates when `prefetch` publishes it.
    func image(forExePath path: String?) -> NSImage? {
        guard let path else { return nil }
        return images[path]
    }

    /// Ensures each executable's icon is available: from memory, then the on-disk cache,
    /// then by extracting it from the PE resources (off-main) and publishing it.
    /// Idempotent and cheap to call on every appear — known, in-flight and icon-less
    /// executables are skipped.
    func prefetch(_ exePaths: [String]) {
        var toExtract: [String] = []
        for path in exePaths {
            if images[path] != nil || inFlight.contains(path) || misses.contains(path) { continue }
            if let img = NSImage(contentsOf: Self.cacheURL(path)) { images[path] = img; continue }
            inFlight.insert(path)
            toExtract.append(path)
        }
        guard !toExtract.isEmpty else { return }
        Task { [weak self] in
            for path in toExtract {
                // One exe at a time: gentle on the disk, tiles fill in progressively.
                let data = await Task.detached(priority: .utility) {
                    WindowsIconExtractor.extractIconPNGWithFallback(exePath: path)
                }.value
                guard let self else { return }
                if let data {
                    try? FileManager.default.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
                    try? data.write(to: Self.cacheURL(path), options: .atomic)
                    if let img = NSImage(data: data) { self.images[path] = img }
                } else {
                    self.misses.insert(path)   // no embedded icon → fall back to initials
                }
                self.inFlight.remove(path)
            }
        }
    }
}
