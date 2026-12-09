// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// The Steam destination. If a native macOS Steam is already installed, it's used
/// by default; otherwise Unported can install the Windows client into its own prefix.
struct SteamView: View {
    @Environment(AppLibrary.self) private var library
    @Bindable var manager: SteamManager
    /// Whether the Wine-prefix Steam client is currently running.
    let isRunning: Bool
    let onInstall: () -> Void
    let onLaunch: () -> Void
    let onLaunchNative: () -> Void
    /// Bring the running Windows client forward (replaces "Lancer" while it runs).
    var onShow: () -> Void = {}
    /// Bring the running native Steam forward (replaces "Lancer" while it runs).
    var onShowNative: () -> Void = {}
    /// Download and install the native macOS Steam (offered when it's absent).
    var onInstallNative: () -> Void = {}
    /// Un-stick a Windows Steam client self-update frozen at a percentage: restart Steam
    /// and inhibit the self-update bootstrapper so it boots with the current client.
    var onRepair: () -> Void = {}
    /// Re-enable Steam's client self-update (after it was inhibited by Repair).
    var onAllowUpdate: () -> Void = {}

    @State private var showWindowsClient = false
    /// Native Steam running, kept current by the workspace launch/quit notifications.
    @State private var nativeRunning = SteamManager.isNativeSteamRunning

    private var busy: Bool {
        switch manager.phase {
        case .downloading, .installing: return true
        default: break
        }
        switch manager.nativePhase {
        case .downloading, .installing: return true
        default: return false
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                panel.frame(width: 520).padding(40)
                Spacer(minLength: 40)
            }
            .frame(maxWidth: .infinity, minHeight: 560)
        }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            nativeRunning = SteamManager.isNativeSteamRunning
        }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            nativeRunning = SteamManager.runningNativeSteam(excluding: quit?.processIdentifier) != nil
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            StoreIconView(logo: nil, initials: "ST",
                          gradient: [Color(red: 0.10, green: 0.16, blue: 0.24),
                                     Color(red: 0.10, green: 0.42, blue: 0.66)],
                          size: 88, symbol: "cart")
                .padding(.bottom, 20)

            Text("Steam")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 6)
            Text("Installez Steam, connectez-vous, téléchargez et jouez à vos jeux — comme sur un PC.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 28)

            if busy {
                progress
            } else if SteamManager.hasNativeSteam {
                nativeActions
            } else {
                noNativeActions
            }

            if case .failed(let msg) = manager.phase {
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center).padding(.top, 12)
            }
            if case .failed(let msg) = manager.nativePhase {
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center).padding(.top, 12)
            }
        }
        .padding(40)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.r2xl))
    }

    // MARK: Native Steam (default when installed)

    @ViewBuilder private var nativeActions: some View {
        VStack(spacing: 12) {
            if nativeRunning {
                Label("Steam est en cours d'exécution", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.success)
            }
            let native = SteamClientAction(isRunning: nativeRunning)
            Button(action: native == .show ? onShowNative : onLaunchNative) {
                Label(native.title(windowsClient: false), systemImage: native.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

            Label("Steam est déjà installé sur votre Mac (version native) — utilisé par défaut.",
                  systemImage: "checkmark.seal.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            DisclosureGroup(isExpanded: $showWindowsClient) {
                VStack(spacing: 10) {
                    Text("Pour les jeux disponibles uniquement sur Windows, vous pouvez aussi installer le client Steam Windows dans un préfixe Wine dédié.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                    wineActions
                }
                .padding(.top, 10)
            } label: {
                Text("Jeux Windows uniquement ?")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            .tint(Theme.accent)
            .padding(.top, 4)
        }
    }

    // MARK: No native Steam yet — offer to install it, then the Windows client

    /// Shown when no native macOS Steam is installed. The native client is offered
    /// first: it runs without Wine, so it is unaffected by the engine's Wine version
    /// (the Windows client's CEF interface currently depends on it).
    @ViewBuilder private var noNativeActions: some View {
        VStack(spacing: 12) {
            Button(action: onInstallNative) {
                Label("Installer Steam pour Mac", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

            Text("Télécharge Steam.app depuis Valve et l'installe dans vos Applications. Version native macOS : pas de Wine, pas d'émulation, aucun mot de passe demandé.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            Divider().padding(.vertical, 4)

            Text("Client Steam Windows")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            wineActions
        }
    }

    // MARK: Windows client (Wine prefix)

    @ViewBuilder private var wineActions: some View {
        VStack(spacing: 12) {
            if SteamManager.isInstalled {
                if isRunning {
                    Label("Le client Windows est en cours d'exécution", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.success)
                }
                let windows = SteamClientAction(isRunning: isRunning)
                Button(action: windows == .show ? onShow : onLaunch) {
                    Label(windows.title(windowsClient: true), systemImage: windows.systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

                Text("La bibliothèque et les téléchargements restent dans son préfixe dédié, isolé de vos fichiers personnels.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)

                Divider().padding(.vertical, 2)
                if SteamManager.isClientAutoUpdateInhibited {
                    Label("Mise à jour automatique de Steam désactivée", systemImage: "pause.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Button(action: onAllowUpdate) {
                        Label("Réactiver la mise à jour de Steam", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    Text("Steam démarre avec le client actuel (la connexion et les téléchargements de jeux fonctionnent). Réactivez la mise à jour quand vous voulez passer à la dernière version du client.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                } else {
                    Button(action: onRepair) {
                        Label("Débloquer la mise à jour de Steam", systemImage: "wrench.and.screwdriver")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    Text("La mise à jour de Steam reste bloquée à un pourcentage ? Ceci redémarre Steam et désactive sa mise à jour automatique (qui restait coincée), pour qu'il démarre avec le client actuel. Réversible.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                }
            } else {
                Button(action: onInstall) {
                    Label("Installer Steam (Windows)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(library.environment?.isValid != true)

                Text("Télécharge le client Steam officiel et l'installe dans un préfixe Wine dédié.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var progress: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            switch manager.phase {
            case .downloading:
                Text("Téléchargement du client Steam…").font(.system(size: 14, weight: .semibold))
            case .installing:
                Text("Installation de Steam…").font(.system(size: 14, weight: .semibold))
                Text("Cela peut prendre un moment.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            default:
                switch manager.nativePhase {
                case .downloading:
                    Text("Téléchargement de Steam pour Mac…").font(.system(size: 14, weight: .semibold))
                case .installing:
                    Text("Installation de Steam pour Mac…").font(.system(size: 14, weight: .semibold))
                default:
                    Text("Préparation…").font(.system(size: 14, weight: .semibold))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(Color.secondary.opacity(0.10)))
    }
}
