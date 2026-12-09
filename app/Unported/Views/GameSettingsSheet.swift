// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Per-game settings: graphics renderer, window mode, virtual-desktop resolution
/// and advanced environment overrides. Applies to Windows games run under Wine
/// (the options are irrelevant for native-emulator and Steam-managed entries).
struct GameSettingsSheet: View {
    @Environment(AppLibrary.self) private var library
    let app: WindowsApp
    let onClose: () -> Void

    @State private var compatibility: Bool
    @State private var virtualDesktop: Bool
    @State private var resolution: String
    @State private var envText: String
    @State private var metalHUD: Bool

    init(app: WindowsApp, onClose: @escaping () -> Void) {
        self.app = app
        self.onClose = onClose
        _compatibility = State(initialValue: app.compatibilityRenderer)
        _virtualDesktop = State(initialValue: app.virtualDesktop)
        _resolution = State(initialValue: app.virtualDesktopResolution)
        _envText = State(initialValue: Self.envString(app.customEnvironment))
        _metalHUD = State(initialValue: app.metalHUD)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    graphicsSection
                    if virtualDesktop { resolutionSection }
                    environmentSection
                }
            }
            .frame(maxHeight: 360)
            footer
        }
        .padding(28)
        .frame(width: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
    }

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(app: app, artwork: TileArtwork.resolved(for: app), size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 18, weight: .semibold))
                Text("Réglages du jeu").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    private var graphicsSection: some View {
        section("Affichage") {
            Toggle(isOn: $compatibility) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mode compatibilité (WineD3D)").font(.system(size: 13))
                    Text("Force le rendu Wine au lieu de D3DMetal. Pour les jeux GameMaker qui plantent à l'ouverture.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            Toggle(isOn: $virtualDesktop) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fenêtre unique (bureau virtuel)").font(.system(size: 13))
                    Text("Contient le jeu dans une seule fenêtre Wine. Évite les bugs multi-fenêtres.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            Toggle(isOn: $metalHUD) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HUD Metal (FPS)").font(.system(size: 13))
                    Text("Superpose le compteur d'images par seconde d'Apple sur le jeu. Pratique pour voir s'il tourne en FPS débridés (ventilos).")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private var resolutionSection: some View {
        section("Résolution du bureau virtuel") {
            Picker("Résolution", selection: $resolution) {
                ForEach(WindowsApp.virtualDesktopPresets, id: \.self) { res in
                    Text(res).tag(res)
                }
                // Keep any custom value saved earlier selectable.
                if !WindowsApp.virtualDesktopPresets.contains(resolution) {
                    Text(resolution).tag(resolution)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private var environmentSection: some View {
        section("Variables d'environnement (avancé)") {
            Text("Une par ligne, au format CLÉ=valeur. Écrase les valeurs par défaut de Wine.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            TextEditor(text: $envText)
                .font(.system(size: 12, design: .monospaced))
                .frame(height: 88)
                .padding(6)
                .background(.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.separator, lineWidth: 0.5))
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Annuler", action: onClose).buttonStyle(.bordered).keyboardShortcut(.cancelAction)
            Button("Enregistrer") { apply(); onClose() }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .semibold)).tracking(0.5).textCase(.uppercase)
                .foregroundStyle(Theme.accent)
            content()
        }
    }

    private func apply() {
        library.setCompatibilityRenderer(app, compatibility)
        library.setVirtualDesktop(app, virtualDesktop)
        library.setMetalHUD(app, metalHUD)
        // nil when it matches the default, so we don't persist redundant entries.
        library.setVirtualDesktopResolution(app, resolution == "1280x720" ? nil : resolution)
        library.setCustomEnvironment(app, Self.parseEnv(envText))
    }

    // MARK: - KEY=VALUE text ⇆ dictionary

    private static func parseEnv(_ text: String) -> [String: String] {
        var dict: [String: String] = [:]
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            dict[key] = String(line[line.index(after: eq)...])
        }
        return dict
    }

    private static func envString(_ dict: [String: String]?) -> String {
        (dict ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
    }
}
