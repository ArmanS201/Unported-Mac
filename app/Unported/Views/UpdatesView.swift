// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "Mises à jour" pane: shows the app version, the installed Apple Game Porting
/// Toolkit engine (vs the project's GitHub releases) and the managed
/// console emulators — Astris (vs GitHub releases) and Dolphin (vs the Dolphin update
/// API) — installing newer ones on request. Steam updates itself, so it isn't managed here.
struct UpdatesView: View {
    @Environment(AppLibrary.self) private var library
    var engine: EngineManager
    var emulators: EmulatorManager
    @State private var confirmReset = false
    @AppStorage(SteamManager.metalHUDKey) private var steamMetalHUD = true
    @AppStorage(MetalFXDLSS.settingKey) private var dlssMetalFX = true

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (build \(build))"
    }

    private var engineVersionText: String {
        EngineManager.installedVersion ?? "non installé"
    }

    private var astrisInstalled: Bool { EmulatorManager.isAvailable(EmulatorManager.astris) }
    private var astrisVersionText: String {
        if let v = EmulatorManager.installedVersion(for: EmulatorManager.astris.id) { return v }
        return astrisInstalled ? "version inconnue" : "non installé"
    }

    private var dolphinInstalled: Bool { EmulatorManager.isAvailable(EmulatorManager.dolphin) }
    private var dolphinVersionText: String {
        if let v = EmulatorManager.installedVersion(for: EmulatorManager.dolphin.id) { return "révision \(v)" }
        return dolphinInstalled ? "version inconnue" : "non installé"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                appCard
                if rosettaNeeded { rosettaCard }
                engineCard
                steamCard
                astrisCard
                dolphinCard
                reconfigureCard
                footnote
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .background(.clear)
        .task { await engine.refreshUpdateStatus() }
        .task { await emulators.refreshAstrisUpdateStatus() }
        .task { await emulators.refreshDolphinUpdateStatus() }
    }

    /// The shared emulator `phase` only applies to the card whose emulator is the one
    /// currently installing/updating; every other card treats it as idle. This keeps a
    /// Dolphin download or failure from bleeding onto the Astris card and vice versa.
    private func phase(for id: String) -> EmulatorManager.Phase {
        emulators.busyEmulatorID == id ? emulators.phase : .idle
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Système")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6).textCase(.uppercase)
                .foregroundStyle(Theme.accent)
            Text("Mises à jour")
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(Theme.textPrimary)
            Text("Gardez le moteur Wine/D3DMetal et les émulateurs (Switch, GameCube/Wii) à jour.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    // MARK: App

    private var appCard: some View {
        card {
            HStack(spacing: 14) {
                icon("app.badge", Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Application Unported").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Version \(appVersion)")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
            }
        }
    }

    // MARK: Rosetta

    /// The GPTK engine is Intel-only: on Apple silicon it needs Rosetta 2.
    private var rosettaNeeded: Bool {
        guard let wine = library.environment?.winePath else { return false }
        return Rosetta.isNeeded(forExecutable: wine)
    }

    private var rosettaCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("cpu.fill", RosettaInstaller.shared.isInstalled ? Theme.textSecondary : .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Rosetta 2").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(RosettaInstaller.shared.isInstalled
                             ? "Installé · requis par le moteur Wine (Intel)"
                             : "Non installé · requis pour lancer Wine, Steam Windows et les jeux PC")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                }
                if !RosettaInstaller.shared.isInstalled {
                    RosettaInstallButton()
                }
            }
        }
    }

    // MARK: Steam games

    private var steamCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("gamecontroller", Theme.textSecondary)
                    Text("Jeux Steam").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                Toggle(isOn: $steamMetalHUD) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Metal HUD")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Text("Affiche les FPS et le temps par image sur les jeux Steam. Pour les jeux lancés depuis Steam, le changement s'applique au prochain démarrage de Steam.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.accent)
                Toggle(isOn: $dlssMetalFX) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DLSS via MetalFX")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Text("Les jeux DirectX 11 et 12 voient une carte NVIDIA RTX et peuvent proposer le DLSS, traduit en MetalFX par D3DMetal. À désactiver si un jeu se comporte mal. Pour les jeux lancés depuis Steam, le changement s'applique au prochain démarrage de Steam.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.accent)
                Divider().opacity(0.4)
                StorageMoveRow(place: SteamManager.storage, title: "Stockage de Steam et des jeux",
                               busyReason: { WineRunner.isSteamClientRunning() ? "Quittez Steam avant de le déplacer." : nil })
            }
        }
    }

    // MARK: Engine

    @ViewBuilder private var engineCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("cpu", Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Apple Game Porting Toolkit · D3DMetal").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(EngineManager.isInstalled ? "Version installée : \(engineVersionText)" : "Non installé")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    engineStatusControl
                }
                engineDetail
            }
        }
    }

    @ViewBuilder private var engineStatusControl: some View {
        if engine.isBusy {
            EmptyView()   // progress shown by `engineDetail` below
        } else if engine.isCheckingUpdate {
            ProgressView().controlSize(.small)
        } else if let update = engine.availableUpdate {
            Button {
                Task {
                    if let env = await engine.downloadAndInstall(update) { library.setEnvironment(env) }
                }
            } label: {
                Label("Mettre à jour", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
        } else if EngineManager.isInstalled {
            Button {
                Task { await engine.refreshUpdateStatus() }
            } label: {
                Label("Vérifier", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var engineDetail: some View {
        switch engine.phase {
        case .downloading(let p):
            progressRow("Téléchargement du moteur…", value: p)
        case .verifying:
            progressRow("Vérification de l'intégrité…", value: nil)
        case .extracting:
            progressRow("Installation…", value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            VStack(alignment: .leading, spacing: 6) {
                if let update = engine.availableUpdate {
                    statusLine("Nouvelle version \(update.version) disponible.",
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Quittez Steam et vos jeux Windows avant de mettre à jour. Le moteur actuel est gardé en sauvegarde.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if engine.isCheckingUpdate {
                    statusLine("Recherche de mises à jour…", color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
                } else if EngineManager.isInstalled {
                    statusLine(engine.latestRelease == nil || EngineManager.installedVersion == nil
                               ? "Moteur installé." : "Le moteur est à jour.",
                               color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
                } else {
                    statusLine("Moteur non installé.", color: Theme.textSecondary, symbol: "xmark.circle", tint: Theme.textTertiary)
                }
            }
        }
    }

    // MARK: Astris (Switch emulator)

    @ViewBuilder private var astrisCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("gamecontroller", Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Astris · Émulateur Switch").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(astrisInstalled ? "Version installée : \(astrisVersionText)" : "Non installé")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    astrisStatusControl
                }
                astrisDetail
            }
        }
    }

    @ViewBuilder private var astrisStatusControl: some View {
        switch phase(for: EmulatorManager.astris.id) {
        case .downloading, .extracting:
            EmptyView()   // progress shown by `astrisDetail` below (avoids a double spinner)
        default:
            if emulators.isCheckingAstrisUpdate {
                ProgressView().controlSize(.small)
            } else if emulators.availableAstrisUpdate != nil {
                Button {
                    Task { await emulators.updateAstris() }
                } label: {
                    Label("Mettre à jour", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if astrisInstalled {
                Button {
                    Task { await emulators.refreshAstrisUpdateStatus() }
                } label: {
                    Label("Vérifier", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task {
                        _ = await emulators.ensure(EmulatorManager.astris) { _ in }
                        await emulators.refreshAstrisUpdateStatus()
                    }
                } label: {
                    Label("Télécharger", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    @ViewBuilder private var astrisDetail: some View {
        switch phase(for: EmulatorManager.astris.id) {
        case .downloading(let p):
            progressRow("Téléchargement d'Astris…", value: p)
        case .extracting:
            progressRow("Installation…", value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            if let update = emulators.availableAstrisUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    statusLine("Nouvelle version \(update.version) disponible.",
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Fermez Astris avant de le mettre à jour.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                }
            } else if emulators.isCheckingAstrisUpdate {
                statusLine("Recherche de mises à jour…", color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
            } else if astrisInstalled {
                statusLine("Astris est à jour.", color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
            } else {
                statusLine("Astris s'installe au premier lancement d'un jeu Switch.",
                           color: Theme.textSecondary, symbol: "arrow.down.circle", tint: Theme.textTertiary)
            }
        }
    }

    // MARK: Dolphin (GameCube / Wii emulator)

    @ViewBuilder private var dolphinCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("opticaldisc", Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Dolphin · Émulateur GameCube / Wii").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(dolphinInstalled ? "Version installée : \(dolphinVersionText)" : "Non installé")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    dolphinStatusControl
                }
                dolphinDetail
            }
        }
    }

    @ViewBuilder private var dolphinStatusControl: some View {
        switch phase(for: EmulatorManager.dolphin.id) {
        case .downloading, .extracting:
            EmptyView()   // progress shown by `dolphinDetail` below (avoids a double spinner)
        default:
            if emulators.isCheckingDolphinUpdate {
                ProgressView().controlSize(.small)
            } else if emulators.availableDolphinUpdate != nil {
                Button {
                    Task { await emulators.updateDolphin() }
                } label: {
                    Label("Mettre à jour", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if dolphinInstalled {
                Button {
                    Task { await emulators.refreshDolphinUpdateStatus() }
                } label: {
                    Label("Vérifier", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task {
                        _ = await emulators.ensure(EmulatorManager.dolphin) { _ in }
                        await emulators.refreshDolphinUpdateStatus()
                    }
                } label: {
                    Label("Télécharger", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    @ViewBuilder private var dolphinDetail: some View {
        switch phase(for: EmulatorManager.dolphin.id) {
        case .downloading(let p):
            progressRow("Téléchargement de Dolphin…", value: p)
        case .extracting:
            progressRow("Installation…", value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            if let update = emulators.availableDolphinUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    statusLine("Nouvelle révision \(update) disponible.",
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Fermez vos jeux GameCube/Wii avant de mettre à jour.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                }
            } else if emulators.isCheckingDolphinUpdate {
                statusLine("Recherche de mises à jour…", color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
            } else if dolphinInstalled {
                statusLine("Dolphin est à jour.", color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
            } else {
                statusLine("Dolphin s'installe au premier lancement d'un jeu GameCube/Wii.",
                           color: Theme.textSecondary, symbol: "arrow.down.circle", tint: Theme.textTertiary)
            }
        }
    }

    // MARK: Reconfigure (maintenance)

    private var reconfigureCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("arrow.counterclockwise", Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Reconfigurer Unported").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Réinstaller le moteur et les émulateurs gérés")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        confirmReset = true
                    } label: {
                        Label("Reconfigurer", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                }
                Text("Le moteur GPTK/Wine et les émulateurs gérés sont supprimés puis réinstallés depuis l'écran d'accueil. Votre bibliothèque, vos sauvegardes et vos données Switch (clés, firmware) sont conservées.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("Reconfigurer Unported ?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reconfigurer", role: .destructive) {
                Task { await library.resetEngines() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Le moteur GPTK/Wine et les émulateurs gérés seront supprimés et pourront être réinstallés depuis l'écran d'accueil. Votre bibliothèque de jeux, vos données de sauvegarde et vos données Switch (clés, firmware) sont conservées.")
        }
    }

    private var footnote: some View {
        Text("Vos jeux Steam se mettent à jour via Steam. Si la mise à jour du client Steam se bloque, utilisez « Débloquer la mise à jour de Steam » sur la page Steam. L'app Unported est compilée localement (pas de mise à jour automatique).")
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Bits

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    private func icon(_ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background(Circle().fill(tint.opacity(0.12)))
    }

    private func progressRow(_ label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
            if let value {
                ProgressView(value: value)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func statusLine(_ text: String, color: Color, symbol: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(tint)
            Text(text).font(.system(size: 12.5)).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
