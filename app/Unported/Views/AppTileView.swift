// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Main-actor cache of tile cover art, keyed by app id. Resolving + decoding art is
/// disk I/O, so we do it once per game and memoize the result (including a nil "no art"
/// answer, so we don't re-probe the disk on every hover/scroll-recycle).
///
/// Source today: a Steam game's locally-cached library capsule
/// (`…/Steam/appcache/librarycache/<appid>/library_600x900.jpg`). Switch ROM icons need
/// decrypting the ROM with the user's keys (à la Astris/LibHac) — tracked separately;
/// those tiles fall back to the initials squircle until then.
@MainActor
enum TileArtwork {
    static var cache: [UUID: NSImage?] = [:]

    static func image(for app: WindowsApp) -> NSImage? {
        if let cached = cache[app.id] { return cached }
        let value = load(app)
        // A missing capsule isn't final: Steam writes it to its cache the first time
        // the game is shown there, so only successes are memoized.
        if value != nil { cache[app.id] = value }
        return value
    }

    /// The best icon for a library entry, from every source: a user-chosen logo,
    /// a Switch ROM's extracted icon, a Steam game's capsule, or a Windows `.exe`'s
    /// embedded icon — else nil (the caller draws the initials squircle). Shared by
    /// the tiles and the info sheet so both show the same artwork.
    static func resolved(for app: WindowsApp) -> NSImage? {
        // A user-chosen logo always wins, whatever the platform.
        if let path = app.artworkPath, let img = cachedCustomLogo(at: path) { return img }
        if let id = app.switchTitleID { return SwitchIconStore.shared.image(forTitleID: id) }
        if let steam = image(for: app) { return steam }
        if app.platform == .windows { return WindowsIconStore.shared.image(forExePath: app.exePath) }
        return nil
    }

    /// Memoized decode of a custom logo file, so editing it once doesn't re-decode
    /// on every tile render. Keyed by path; a nil means "this file couldn't load".
    private static var customLogos: [String: NSImage?] = [:]
    private static func cachedCustomLogo(at path: String) -> NSImage? {
        if let cached = customLogos[path] { return cached }
        let img = NSImage(contentsOfFile: path)
        customLogos[path] = img
        return img
    }

    private static func load(_ app: WindowsApp) -> NSImage? {
        guard let appID = app.steamAppID else { return nil }
        let dir = SteamManager.prefixURL
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/appcache/librarycache/\(appID)",
                                    isDirectory: true)
        // Prefer the portrait capsule (fills the square tile cleanly); fall back to the
        // landscape header if that's all Steam cached for this game.
        for name in ["library_600x900.jpg", "library_header.jpg"] {
            let url = dir.appendingPathComponent(name)
            if let img = NSImage(contentsOf: url) { return img }
        }
        return nil
    }
}

/// Main-actor cache of the (stable) on-disk size string, keyed by exe path. The
/// size is a `stat()` the OS caches, but it was being read inside `body` — so a
/// hover or a scroll-recycle re-stat'd every tile. We memoize the size only;
/// the "last used" half of the subtitle stays freshly formatted so its relative
/// timestamp keeps ticking.
@MainActor
private enum TileSizeCache {
    static var cache: [String: String?] = [:]
    static func sizeString(for app: WindowsApp) -> String? {
        if let cached = cache[app.exePath] { return cached }
        let value = app.sizeString          // the disk stat, computed once
        cache[app.exePath] = value
        return value
    }
}

struct AppTileView: View {
    let app: WindowsApp
    let isRunning: Bool
    let onLaunch: () -> Void
    let onRemove: () -> Void
    var onToggleCompat: () -> Void = {}
    var onToggleDesktop: () -> Void = {}
    var onShowSaves: () -> Void = {}
    var onChooseEmulator: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onShowInfo: () -> Void = {}
    /// Opens this game's own speedrun chrono (per-game PB/golds records).
    var onSpeedrun: () -> Void = {}
    /// Import a save file from another emulator into this retro game's slot.
    /// Called with nil to mean "ask the user to pick a file".
    var onImportSave: (URL?) -> Void = { _ in }

    @State private var hovering = false
    /// A save file is being dragged over this tile — highlight it as a drop target.
    @State private var savesDropTargeted = false

    /// Only emulated console games have an importable save slot — Windows games keep
    /// theirs inside the Wine prefix, and Switch/Steam titles aren't ours to manage.
    private var acceptsSaveDrop: Bool { app.platform == .console && !isRunning }

    /// Cover art for the tile: a Switch game's icon extracted from its ROM (via the
    /// observable store, so the tile fills in when extraction finishes), otherwise a
    /// Steam capsule, otherwise nil → the initials squircle.
    private var artwork: NSImage? { TileArtwork.resolved(for: app) }

    /// Subtitle built from the cached size + a freshly formatted "last used", so
    /// no disk I/O happens during render and the relative time stays current.
    private var subtitle: String {
        if let size = TileSizeCache.sizeString(for: app) {
            return "\(size) · \(app.lastUsedString)"
        }
        return app.lastUsedString
    }

    var body: some View {
        Button(action: onLaunch) {
            VStack(spacing: 14) {
                ZStack(alignment: .topTrailing) {
                    AppIconView(app: app, artwork: artwork, size: 88)
                    if isRunning {
                        Circle()
                            .fill(Theme.success)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                            .offset(x: 3, y: -3)
                    }
                }

                VStack(spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if isRunning {
                        Text("En cours d'utilisation…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.success)
                            .lineLimit(1)
                    } else {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.rLg))
            .overlay {
                if savesDropTargeted {
                    RoundedRectangle(cornerRadius: Theme.rLg)
                        .strokeBorder(Theme.success, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
            }
            .offset(y: hovering ? -2 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
        // Drop a save file straight onto a retro tile. Only accept files we can
        // actually place in a slot, so an unrelated drag doesn't light the tile up.
        .dropDestination(for: URL.self) { urls, _ in
            guard acceptsSaveDrop, let url = urls.first(where: { RetroSaveImport.classify($0) != nil })
            else { return false }
            onImportSave(url)
            return true
        } isTargeted: { targeted in
            savesDropTargeted = targeted && acceptsSaveDrop
        }
        .contextMenu {
            Button("Lancer", systemImage: "play.fill", action: onLaunch)
            Button("Informations…", systemImage: "info.circle", action: onShowInfo)
            if app.category == .game {
                Button("Chrono Speedrun", systemImage: "stopwatch", action: onSpeedrun)
            }
            if app.isSteamGame || app.id == SteamManager.appID {
                // Steam client / Steam-managed game: managed entirely inside Steam.
                Label("Géré par Steam", systemImage: "cart")
            } else {
                steamlessMenu
            }
        }
    }

    @ViewBuilder private var steamlessMenu: some View {
        // Reveal the launchable file. Windows games point at an executable (.exe/.msi);
        // emulated games point at a ROM/disc image, so the label adapts.
        Button(app.platform == .windows ? "Afficher le fichier dans le Finder"
                                         : "Afficher la ROM dans le Finder",
               systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([app.exeURL])
        }
        if app.needsEmulator {
            Divider()
            Button(app.emulatorMissing ? "Choisir l'émulateur…" : "Changer l'émulateur…",
                   systemImage: "gamecontroller", action: onChooseEmulator)
        }
        // Retro games keep their saves in our own Saves/<core> folder, so we can
        // both reveal them and drop a save in from another emulator.
        if app.platform == .console {
            Divider()
            Button("Importer une sauvegarde…", systemImage: "square.and.arrow.down") {
                onImportSave(nil)
            }
            Button("Afficher les sauvegardes", systemImage: "externaldrive.badge.timemachine",
                   action: onShowSaves)
        }
        // Wine-only options: saves live in the Wine prefix, and the compatibility
        // renderer / virtual desktop are Wine settings — none apply to emulated games.
        if app.platform == .windows {
            Divider()
            Button("Afficher les sauvegardes", systemImage: "externaldrive.badge.timemachine", action: onShowSaves)
            Button("Réglages du jeu…", systemImage: "slider.horizontal.3", action: onOpenSettings)
            Button(action: onToggleCompat) {
                Label("Mode compatibilité graphique (WineD3D)",
                      systemImage: app.compatibilityRenderer ? "checkmark" : "wand.and.stars")
            }
            Button(action: onToggleDesktop) {
                Label("Fenêtre unique (bureau virtuel)",
                      systemImage: app.virtualDesktop ? "checkmark" : "macwindow")
            }
        }
        Divider()
        Button(role: .destructive, action: onRemove) {
            Label {
                Text("Retirer de la bibliothèque").foregroundStyle(.red)
            } icon: {
                Image(systemName: "trash")
            }
        }
        .foregroundStyle(.red)
    }
}
