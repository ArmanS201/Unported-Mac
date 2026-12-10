// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Read-only detail card for a library entry: where it lives on disk, its size,
/// the runtime that launches it (Wine/D3DMetal, an emulator, or Steam), its Wine
/// prefix, dates, and the per-game flags currently in effect.
struct AppInfoSheet: View {
    @Environment(AppLibrary.self) private var library
    let app: WindowsApp
    let onClose: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    logoRow
                    if !app.isSteamGame, app.exePath.isEmpty == false {
                        row("Path", value: app.exePath, mono: true, reveal: app.exeURL)
                    }
                    row("Size", value: app.sizeString ?? "–")
                    row("Type", value: typeLabel)
                    row("Engine", value: engineLabel)
                    if app.needsEmulator, let emu = app.emulatorPath {
                        row("Emulator", value: emu, mono: true,
                            reveal: app.emulatorIsNative ? URL(fileURLWithPath: emu) : nil)
                    }
                    if let appID = app.steamAppID {
                        row("Steam App ID", value: appID)
                    }
                    if usesWine {
                        row("Wine Prefix", value: app.prefixName, mono: true, open: prefixURL)
                    }
                    if app.platform == .windows {
                        row("Renderer", value: app.compatibilityRenderer ? String(localized: "WineD3D (compatibility)") : "D3DMetal")
                        row("Virtual Desktop", value: app.virtualDesktop ? String(localized: "Yes · \(app.virtualDesktopResolution)") : String(localized: "No"))
                    }
                    row("Added", value: Self.dateFormatter.string(from: app.addedDate))
                    row("Last Launched", value: lastUsed)
                }
                .padding(.bottom, 4)
            }
            .frame(maxHeight: 360)
            footer
        }
        .padding(28)
        .frame(width: 480)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
        // Ensure the icon is available even if the sheet is opened before the tiles
        // prefetched it (Switch ROM icon / Windows .exe icon).
        .task {
            if let id = app.switchTitleID {
                SwitchIconStore.shared.prefetch([(titleID: id, romPath: app.exePath)])
            } else if app.platform == .windows, !app.isSteamGame {
                WindowsIconStore.shared.prefetch([app.exePath])
            }
        }
    }

    /// Resolved game artwork (Switch ROM icon / Steam capsule / Windows .exe icon).
    /// Reading the stores here establishes observation, so the header fills in if the
    /// icon is still being extracted when the sheet opens.
    private var artwork: NSImage? { TileArtwork.resolved(for: app) }

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(app: app, artwork: artwork, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 18, weight: .semibold))
                Text("Information").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Close", action: onClose).buttonStyle(.borderedProminent).tint(Theme.accent)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 16)
    }

    // MARK: Rows

    /// Lets the user assign a custom cover logo to any game (especially retro/Switch
    /// titles that have no auto-extracted icon), or clear it back to the auto value.
    private var logoRow: some View {
        HStack(spacing: 12) {
            Text("Logo")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 130, alignment: .leading)
            Spacer()
            if app.artworkPath != nil {
                Button("Reset") {
                    library.setArtworkPath(app, nil)
                }
                .buttonStyle(.bordered)
            }
            Button(app.artworkPath == nil ? "Choose a Logo…" : "Change…") {
                chooseLogo()
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
        }
    }

    /// Open a file picker for an image to use as this app's cover.
    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg]
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        library.setArtworkPath(app, url.path)
    }

    /// One label/value line, with optional monospaced value and a Finder action.
    @ViewBuilder
    private func row(_ label: LocalizedStringKey, value: String, mono: Bool = false,
                     reveal: URL? = nil, open: URL? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 130, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: mono ? .monospaced : .default))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let reveal {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([reveal])
                } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
            } else if let open {
                Button {
                    try? FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(open)
                } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless)
                    .help("Open Folder")
            }
        }
    }

    // MARK: Derived values

    private var prefixURL: URL { library.prefixURL(for: app) }

    /// A Wine prefix only exists when the game actually runs under Wine: a Windows
    /// app, or an emulated game whose emulator is a Windows `.exe`. Native emulators
    /// (Astris, Dolphin…) and Steam games don't use this app's per-game prefix.
    private var usesWine: Bool {
        guard !app.isSteamGame else { return false }
        if app.platform == .windows { return true }
        return app.emulatorPath != nil && !app.emulatorIsNative
    }

    private var typeLabel: String {
        if app.isSteamGame { return String(localized: "Steam game") }
        switch app.platform {
        case .windows:        return app.category == .tool ? String(localized: "Windows tool") : String(localized: "Windows game")
        case .console:        return String(localized: "Console game (emulated)")
        case .nintendoSwitch: return String(localized: "Nintendo Switch game")
        }
    }

    private var engineLabel: String {
        if app.isSteamGame { return "Steam · Wine (D3DMetal)" }
        switch app.platform {
        case .windows:
            return app.compatibilityRenderer ? "Wine · WineD3D" : "Wine · D3DMetal"
        case .console, .nintendoSwitch:
            guard let emu = app.emulatorPath else { return String(localized: "Built-in emulator (libretro)") }
            return app.emulatorIsNative ? String(localized: "Native macOS emulator")
                                        : String(localized: "Windows emulator (\(URL(fileURLWithPath: emu).lastPathComponent))")
        }
    }

    private var lastUsed: String {
        app.lastUsedDate.map(Self.dateFormatter.string(from:)) ?? String(localized: "Never launched")
    }
}
