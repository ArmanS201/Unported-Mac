// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// The Astris (Nintendo Switch) destination: the same "store" pattern as SteamView.
/// Unported downloads and manages Astris like a third-party app: install it here, open it
/// standalone (its own library/UI), and launching a Switch game from the library opens
/// Astris on that ROM. Unported never fetches or bundles Nintendo keys/firmware: Astris
/// surfaces its own setup assistant on first run.
struct AstrisView: View {
    @Bindable var manager: EmulatorManager
    let onInstall: () -> Void
    let onUpdate: () -> Void
    let onOpen: () -> Void
    /// Delete the copy Unported downloaded (asked for confirmation first).
    var onRemove: () -> Void = {}

    @State private var confirmRemove = false

    private var astris: BuiltInEmulator { EmulatorManager.astris }
    private var isInstalled: Bool { EmulatorManager.isAvailable(astris) }

    /// The real Astris logo (its app icon), once the managed/native app is present.
    /// nil → branded fallback squircle.
    private var astrisLogo: NSImage? {
        EmulatorManager.resolvedApp(for: astris).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// True while *this* emulator is downloading/extracting (Astris and Dolphin share
    /// `phase`; a Dolphin update (`busyEmulatorID == "dolphin"`) must not show here).
    private var busy: Bool {
        guard manager.busyEmulatorID == nil || manager.busyEmulatorID == astris.id else { return false }
        switch manager.phase {
        case .downloading, .extracting: return true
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
    }

    private var panel: some View {
        VStack(spacing: 0) {
            StoreIconView(logo: astrisLogo, initials: "AS",
                          gradient: [Color(red: 0.86, green: 0.13, blue: 0.16),
                                     Color(red: 0.45, green: 0.10, blue: 0.55)],
                          size: 88, symbol: "gamecontroller.circle")
                .padding(.bottom, 20)

            Text("Astris")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 6)
            Text(isInstalled
                 ? "Nintendo Switch emulator optimized for Apple silicon. Launch your Switch games straight from your Unported library."
                 : "Nintendo Switch emulator optimized for Apple silicon. Install it, then launch your Switch games straight from your Unported library.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 28)

            if busy {
                progress
            } else if isInstalled {
                installedActions
            } else {
                installActions
            }

            if case .failed(let msg) = manager.phase,
               manager.busyEmulatorID == nil || manager.busyEmulatorID == astris.id {
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center).padding(.top, 12)
            }
        }
        .padding(40)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.r2xl))
    }

    // MARK: Installed (open standalone / update)

    @ViewBuilder private var installedActions: some View {
        VStack(spacing: 12) {
            Button(action: onOpen) {
                Label("Open Astris", systemImage: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

            if let update = manager.availableAstrisUpdate {
                Button(action: onUpdate) {
                    Label("Update to \(update.version)", systemImage: "arrow.down.circle")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.borderless).tint(Theme.accent)
            }

            Label("Launch a Switch game from your library to open it directly in Astris.",
                  systemImage: "gamecontroller.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            Text("Astris manages your Nintendo keys and firmware itself (you provide them from your own console). Unported never downloads or generates them.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center).padding(.top, 2)

            if EmulatorManager.canRemove(astris) {
                Divider().padding(.vertical, 4)
                Button("Remove Astris…", role: .destructive) { confirmRemove = true }
                    .buttonStyle(.bordered)
            }
        }
        .confirmationDialog("Remove Astris?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Astris", role: .destructive, action: onRemove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The Astris app downloaded by Unported will be deleted. Your keys, firmware and Switch saves, which Astris keeps in its own folder, are kept. You can reinstall Astris at any time.")
        }
    }

    // MARK: Not installed

    @ViewBuilder private var installActions: some View {
        VStack(spacing: 12) {
            Button(action: onInstall) {
                Label("Install Astris", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

            Text("Downloads the latest version of Astris (Apple silicon, macOS 14 or later) and manages it for you, with no manual setup.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
    }

    private var progress: some View {
        VStack(spacing: 14) {
            switch manager.phase {
            case .downloading(let p):
                Text("Downloading Astris…").font(.system(size: 14, weight: .semibold))
                ProgressView(value: p).tint(Theme.accent)
                Text("\(Int(p * 100))%").font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            case .extracting:
                ProgressView().controlSize(.large)
                Text("Installing Astris…").font(.system(size: 14, weight: .semibold))
                Text("This may take a moment.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            default:
                ProgressView().controlSize(.large)
                Text("Preparing…").font(.system(size: 14, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(Color.secondary.opacity(0.10)))
    }
}
