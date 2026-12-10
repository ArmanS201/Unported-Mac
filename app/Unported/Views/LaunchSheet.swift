// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

struct LaunchSheet: View {
    @Environment(AppLibrary.self) private var library
    @Bindable var session: LaunchSession
    let onClose: () -> Void
    /// Provided when a compatibility-mode relaunch is possible (game not already in it).
    var onRetryCompatibility: (() -> Void)? = nil

    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, 18)
            phaseContent
            if showLog { logView }
            footer
        }
        .padding(28)
        .frame(width: 440)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
    }

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(app: session.app, artwork: TileArtwork.resolved(for: session.app), size: 60)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.app.name).font(.system(size: 18, weight: .semibold))
                Text(session.app.exeName)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch session.phase {
        case .installingEmulator:
            progressBlock(title: String(localized: "Installing the built-in emulator"),
                          caption: emulatorInstallCaption)
        case .preparingPrefix:
            progressBlock(title: String(localized: "Preparing the Wine prefix"),
                          caption: String(localized: "First launch · creating the Windows environment"))
        case .waitingForSteam:
            progressBlock(title: String(localized: "Waiting for Steam"),
                          caption: String(localized: "Steam is starting · sign in if Steam asks you to"))
        case .launching:
            progressBlock(title: String(localized: "Starting Wine"),
                          caption: "DirectX → Metal · D3DMetal")
        case .running:
            statusBanner(color: Theme.success, text: String(localized: "\(session.app.name) is running"))
        case .handedOffToSteam:
            VStack(alignment: .leading, spacing: 8) {
                statusBanner(color: Theme.success, text: String(localized: "Launch handed over to Steam"))
                Text("Steam is opening \(session.app.name). Follow its progress (download, updates, launch) directly in Steam; the tile will switch to “Running” as soon as the game is up.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
        case .finished(let code):
            statusBanner(color: Theme.textSecondary, text: code == 0 ? String(localized: "The application has quit.") : String(localized: "Exited (code \(code))."))
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 10) {
                statusBanner(color: .orange, text: String(localized: "The launch failed"))
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                if msg == Rosetta.missingMessage {
                    RosettaInstallButton()
                }
                if let retry = onRetryCompatibility {
                    Button {
                        retry()
                    } label: {
                        Label("Retry in compatibility mode (WineD3D)", systemImage: "wand.and.stars")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderless).tint(Theme.accent)
                    Text("Recommended for GameMaker games that crash on startup.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    /// Names the emulator being fetched (Dolphin / Astris) for the game.
    private var emulatorInstallCaption: String {
        if let emu = EmulatorManager.emulator(for: session.app) {
            return String(localized: "First launch · downloading \(emu.name) (\(emu.systemsLabel))")
        }
        return String(localized: "First launch · downloading the native emulator")
    }

    private func progressBlock(title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(caption).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            ProgressView(value: session.progress)
                .progressViewStyle(.linear)
                .tint(Theme.accent)
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(Int(session.progress * 100))%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func statusBanner(color: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(color == Theme.textSecondary ? Theme.textPrimary : color)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.25), lineWidth: 0.5))
    }

    private var logView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(session.log.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(height: 120)
        .padding(8)
        .background(.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 14)
    }

    private var footer: some View {
        HStack {
            Button(showLog ? "Hide Log" : "Log") { showLog.toggle() }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.textSecondary)
            if showLog, !session.log.isEmpty {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.log.joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            primaryButton
        }
        .padding(.top, 16)
    }

    @ViewBuilder private var primaryButton: some View {
        switch session.phase {
        case .running:
            HStack(spacing: 8) {
                Button("Quit App") {
                    WineRunner.shared.terminate(session)
                    library.running.remove(session.app.id)
                    onClose()
                }
                .buttonStyle(.bordered)
                Button("Move to Background") { onClose() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .keyboardShortcut(.cancelAction)
            }
        case .handedOffToSteam:
            // Steam still has to start the game; the session keeps following it.
            Button("Move to Background") { onClose() }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .keyboardShortcut(.cancelAction)
        case .failed, .finished:
            Button("Close") {
                library.running.remove(session.app.id)
                onClose()
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
            .keyboardShortcut(.cancelAction)
        default:
            Button("Cancel") {
                WineRunner.shared.terminate(session)
                library.running.remove(session.app.id)
                onClose()
            }
            .buttonStyle(.bordered)
        }
    }
}
