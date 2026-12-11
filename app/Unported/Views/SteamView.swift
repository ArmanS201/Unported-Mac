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
    /// Bring the running Windows client forward (replaces "Launch" while it runs).
    var onShow: () -> Void = {}
    /// Bring the running native Steam forward (replaces "Launch" while it runs).
    var onShowNative: () -> Void = {}
    /// Download and install the native macOS Steam (offered when it's absent).
    var onInstallNative: () -> Void = {}
    /// Un-stick a Windows Steam client self-update frozen at a percentage: restart Steam
    /// and inhibit the self-update bootstrapper so it boots with the current client.
    var onRepair: () -> Void = {}
    /// Re-enable Steam's client self-update (after it was inhibited by Repair).
    var onAllowUpdate: () -> Void = {}
    /// Delete the Windows client's whole prefix (asked for confirmation first).
    var onRemove: () -> Void = {}

    @State private var showWindowsClient = false
    /// Size of the prefix, measured when "Remove…" is clicked: shown in the confirmation.
    @State private var removeSize: String?
    @State private var measuring = false
    /// Native Steam running, kept current by the workspace launch/quit notifications.
    @State private var nativeRunning = SteamManager.isNativeSteamRunning

    private var busy: Bool {
        if manager.isRemoving { return true }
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
            StoreIconView(logo: nil, initials: "ST", gradient: Theme.steamIconGradient,
                          size: 88, symbol: Theme.steamIconSymbol)
                .padding(.bottom, 20)

            Text("Steam")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 6)
            Text("Install Steam, sign in, download and play your games, just like on a PC.")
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
                Label("Steam is running", systemImage: "checkmark.circle.fill")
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

            Label("Steam is already installed on your Mac (native version) and is used by default.",
                  systemImage: "checkmark.seal.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            DisclosureGroup(isExpanded: $showWindowsClient) {
                VStack(spacing: 10) {
                    Text("For games that are only available on Windows, you can also install the Windows Steam client in a dedicated Wine prefix.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                    wineActions
                }
                .padding(.top, 10)
            } label: {
                Text("Windows-only games?")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            .tint(Theme.accent)
            .padding(.top, 4)
        }
    }

    // MARK: No native Steam yet (offer to install it, then the Windows client)

    /// Shown when no native macOS Steam is installed. The native client is offered
    /// first: it runs without Wine, so it is unaffected by the engine's Wine version
    /// (the Windows client's CEF interface currently depends on it).
    @ViewBuilder private var noNativeActions: some View {
        VStack(spacing: 12) {
            Button(action: onInstallNative) {
                Label("Install Steam for Mac", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

            Text("Downloads Steam.app from Valve and installs it in your Applications folder. Native macOS version: no Wine, no emulation, no password required.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            Divider().padding(.vertical, 4)

            Text("Windows Steam Client")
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
                    Label("The Windows client is running", systemImage: "checkmark.circle.fill")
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

                Text("Its library and downloads stay in its dedicated prefix, isolated from your personal files.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)

                Divider().padding(.vertical, 2)
                if SteamManager.isClientAutoUpdateInhibited {
                    Label("Steam automatic updates turned off", systemImage: "pause.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Button(action: onAllowUpdate) {
                        Label("Turn Steam Updates Back On", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    Text("Steam starts with the current client (sign-in and game downloads work). Turn updates back on when you want to move to the latest client version.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                } else {
                    Button(action: onRepair) {
                        Label("Unblock Steam Update", systemImage: "wrench.and.screwdriver")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    Text("Steam's update stuck at a percentage? This restarts Steam and turns off its automatic update (which was stuck), so it starts with the current client. Reversible.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                }

                Divider().padding(.vertical, 2)
                Button(role: .destructive, action: measureThenConfirm) {
                    HStack(spacing: 6) {
                        if measuring { ProgressView().controlSize(.small) }
                        Text("Remove the Windows Client…").font(.system(size: 12.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(measuring)
                .confirmationDialog("Remove the Windows Steam client?",
                                    isPresented: Binding(get: { removeSize != nil },
                                                         set: { if !$0 { removeSize = nil } }),
                                    titleVisibility: .visible) {
                    Button("Remove Everything", role: .destructive, action: onRemove)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The Windows client, every game installed in it and their local saves will be deleted (\(removeSize ?? "")). Saves synced with Steam Cloud stay on Steam's servers. Steam for Mac is not affected. This cannot be undone.")
                }
            } else {
                Button(action: onInstall) {
                    Label("Install Steam (Windows)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(library.environment?.isValid != true)

                Text("Downloads the official Steam client and installs it in a dedicated Wine prefix.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    /// Measures the prefix (games can weigh 100+ GB), then asks for confirmation.
    private func measureThenConfirm() {
        measuring = true
        let location = SteamManager.storage.location
        Task {
            let size = await Task.detached(priority: .userInitiated) { DataStorage.tally(location).size }.value
            measuring = false
            removeSize = DataStorage.gb(size)
        }
    }

    private var progress: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            if manager.isRemoving {
                Text("Removing Steam…").font(.system(size: 14, weight: .semibold))
                Text("Its games are being deleted. This may take a moment.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                switch manager.phase {
                case .downloading:
                    Text("Downloading the Steam client…").font(.system(size: 14, weight: .semibold))
                case .installing:
                    Text("Installing Steam…").font(.system(size: 14, weight: .semibold))
                    Text("This may take a moment.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                default:
                    switch manager.nativePhase {
                    case .downloading:
                        Text("Downloading Steam for Mac…").font(.system(size: 14, weight: .semibold))
                    case .installing:
                        Text("Installing Steam for Mac…").font(.system(size: 14, weight: .semibold))
                    default:
                        Text("Preparing…").font(.system(size: 14, weight: .semibold))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(Color.secondary.opacity(0.10)))
    }
}
