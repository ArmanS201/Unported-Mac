// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// "Install Rosetta 2" control shared by the launch sheet, the sidebar footer and the
/// System page: button, then a spinner while macOS installs it, then the outcome.
struct RosettaInstallButton: View {
    var compact = false
    private var installer: RosettaInstaller { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if installer.isInstalled {
                Label("Rosetta 2 is installed. You can try again.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: compact ? 10.5 : 12))
                    .foregroundStyle(Theme.success)
            } else if installer.phase == .installing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Installing Rosetta 2…")
                        .font(.system(size: compact ? 10.5 : 12)).foregroundStyle(Theme.textSecondary)
                }
            } else {
                Button {
                    Task { await installer.install() }
                } label: {
                    Label("Install Rosetta 2", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .controlSize(compact ? .small : .regular)
                if !compact {
                    Text("macOS asks for your administrator password. By installing, you accept Apple's Rosetta 2 license.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .failed(let msg) = installer.phase {
                    Text(msg).font(.system(size: 11)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
