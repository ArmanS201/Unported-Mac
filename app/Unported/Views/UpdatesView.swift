// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "Updates" pane: shows the app version, the installed Apple Game Porting
/// Toolkit engine (vs the project's GitHub releases) and the managed
/// console emulators, Astris (vs GitHub releases) and Dolphin (vs the Dolphin update
/// API), installing newer ones on request. Steam updates itself, so it isn't managed here.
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
        EngineManager.installedVersion ?? String(localized: "not installed")
    }

    private var astrisInstalled: Bool { EmulatorManager.isAvailable(EmulatorManager.astris) }
    private var astrisVersionText: String {
        if let v = EmulatorManager.installedVersion(for: EmulatorManager.astris.id) { return v }
        return astrisInstalled ? String(localized: "unknown version") : String(localized: "not installed")
    }

    private var dolphinInstalled: Bool { EmulatorManager.isAvailable(EmulatorManager.dolphin) }
    private var dolphinVersionText: String {
        if let v = EmulatorManager.installedVersion(for: EmulatorManager.dolphin.id) { return String(localized: "revision \(v)") }
        return dolphinInstalled ? String(localized: "unknown version") : String(localized: "not installed")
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
            Text("System")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6).textCase(.uppercase)
                .foregroundStyle(Theme.accent)
            Text("Updates")
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(Theme.textPrimary)
            Text("Keep Unported, the Wine/D3DMetal engine and the emulators (Switch, GameCube/Wii) up to date.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    // MARK: App

    private var appCard: some View {
        @Bindable var updater = AppUpdater.shared
        return card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("app.badge", Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Unported Application").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Version \(appVersion)")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button {
                        updater.checkForUpdates()
                    } label: {
                        Label("Check", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!updater.canCheckForUpdates)
                }
                Toggle(isOn: $updater.automaticallyChecksForUpdates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check for new versions automatically")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Text("Once a day. When a new version is out, Unported offers to install it and restart.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.accent)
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
                             ? "Installed · required by the Wine engine (Intel)"
                             : "Not installed · required to run Wine, Windows Steam and PC games")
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
                    Text("Steam Games").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                Toggle(isOn: $steamMetalHUD) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Metal HUD")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Text("Shows FPS and frame time on Steam games. For games launched from Steam, the change applies the next time Steam starts.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.accent)
                Toggle(isOn: MetalFXDLSS.isSupported ? $dlssMetalFX : .constant(false)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DLSS via MetalFX")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        if MetalFXDLSS.isSupported {
                            Text("DirectX 11 and 12 games see an NVIDIA RTX card and can offer DLSS, which D3DMetal translates to MetalFX. Turn it off if a game misbehaves. For games launched from Steam, the change applies the next time Steam starts.")
                                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Requires macOS 26 or later: D3DMetal does not translate DLSS to MetalFX on earlier versions.")
                                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.accent)
                .disabled(!MetalFXDLSS.isSupported)
                Divider().opacity(0.4)
                StorageMoveRow(place: SteamManager.storage, title: String(localized: "Steam and Games Storage"),
                               busyReason: { WineRunner.isSteamClientRunning() ? String(localized: "Quit Steam before moving it.") : nil })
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
                        Text(EngineManager.isInstalled ? "Installed version: \(engineVersionText)" : "Not installed")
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
                Label("Update", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
        } else if EngineManager.isInstalled {
            Button {
                Task { await engine.refreshUpdateStatus() }
            } label: {
                Label("Check", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var engineDetail: some View {
        switch engine.phase {
        case .downloading(let p):
            progressRow(String(localized: "Downloading the engine…"), value: p)
        case .verifying:
            progressRow(String(localized: "Verifying integrity…"), value: nil)
        case .extracting:
            progressRow(String(localized: "Installing…"), value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            VStack(alignment: .leading, spacing: 6) {
                if let update = engine.availableUpdate {
                    statusLine(String(localized: "New version \(update.version) available."),
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Quit Steam and your Windows games before updating. The current engine is kept as a backup.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if engine.isCheckingUpdate {
                    statusLine(String(localized: "Checking for updates…"), color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
                } else if EngineManager.isInstalled {
                    statusLine(engine.latestRelease == nil || EngineManager.installedVersion == nil
                               ? String(localized: "Engine installed.") : String(localized: "The engine is up to date."),
                               color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
                } else {
                    statusLine(String(localized: "Engine not installed."), color: Theme.textSecondary, symbol: "xmark.circle", tint: Theme.textTertiary)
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
                        Text("Astris · Switch Emulator").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(astrisInstalled ? "Installed version: \(astrisVersionText)" : "Not installed")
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
                    Label("Update", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if astrisInstalled {
                Button {
                    Task { await emulators.refreshAstrisUpdateStatus() }
                } label: {
                    Label("Check", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task {
                        _ = await emulators.ensure(EmulatorManager.astris) { _ in }
                        await emulators.refreshAstrisUpdateStatus()
                    }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    @ViewBuilder private var astrisDetail: some View {
        switch phase(for: EmulatorManager.astris.id) {
        case .downloading(let p):
            progressRow(String(localized: "Downloading Astris…"), value: p)
        case .extracting:
            progressRow(String(localized: "Installing…"), value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            if let update = emulators.availableAstrisUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    statusLine(String(localized: "New version \(update.version) available."),
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Quit Astris before updating it.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                }
            } else if emulators.isCheckingAstrisUpdate {
                statusLine(String(localized: "Checking for updates…"), color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
            } else if astrisInstalled {
                statusLine(String(localized: "Astris is up to date."), color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
            } else {
                statusLine(String(localized: "Astris is installed the first time you launch a Switch game."),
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
                        Text("Dolphin · GameCube / Wii Emulator").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(dolphinInstalled ? "Installed version: \(dolphinVersionText)" : "Not installed")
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
                    Label("Update", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if dolphinInstalled {
                Button {
                    Task { await emulators.refreshDolphinUpdateStatus() }
                } label: {
                    Label("Check", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task {
                        _ = await emulators.ensure(EmulatorManager.dolphin) { _ in }
                        await emulators.refreshDolphinUpdateStatus()
                    }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    @ViewBuilder private var dolphinDetail: some View {
        switch phase(for: EmulatorManager.dolphin.id) {
        case .downloading(let p):
            progressRow(String(localized: "Downloading Dolphin…"), value: p)
        case .extracting:
            progressRow(String(localized: "Installing…"), value: nil)
        case .failed(let msg):
            statusLine(msg, color: Theme.textSecondary, symbol: "exclamationmark.triangle.fill", tint: .orange)
        default:
            if let update = emulators.availableDolphinUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    statusLine(String(localized: "New revision \(update) available."),
                               color: Theme.textPrimary, symbol: "sparkles", tint: Theme.accent)
                    Text("Quit your GameCube/Wii games before updating.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                }
            } else if emulators.isCheckingDolphinUpdate {
                statusLine(String(localized: "Checking for updates…"), color: Theme.textSecondary, symbol: "arrow.triangle.2.circlepath", tint: Theme.textSecondary)
            } else if dolphinInstalled {
                statusLine(String(localized: "Dolphin is up to date."), color: Theme.textSecondary, symbol: "checkmark.circle.fill", tint: Theme.success)
            } else {
                statusLine(String(localized: "Dolphin is installed the first time you launch a GameCube/Wii game."),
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
                        Text("Reconfigure Unported").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Reinstall the engine and the managed emulators")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        confirmReset = true
                    } label: {
                        Label("Reconfigure", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                }
                Text("The GPTK/Wine engine and the managed emulators are deleted, then reinstalled from the welcome screen. Your library, your saves and your Switch data (keys, firmware) are kept.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("Reconfigure Unported?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reconfigure", role: .destructive) {
                Task { await library.resetEngines() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The GPTK/Wine engine and the managed emulators will be deleted and can be reinstalled from the welcome screen. Your game library, your save data and your Switch data (keys, firmware) are kept.")
        }
    }

    private var footnote: some View {
        Text("Your Steam games update through Steam. If the Steam client update gets stuck, use “Unblock Steam Update” on the Steam page. The Unported app is built locally (no automatic updates).")
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Bits

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassBackground(cornerRadius: 14)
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
