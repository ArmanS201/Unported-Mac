// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Combine

/// Live Liquid-Glass HUD for a running app: host thermal state, CPU and memory
/// load, and play time. Shown when a running tile is clicked in "En cours".
///
/// It deliberately does NOT show the game's FPS: that lives inside the game's own
/// (Wine) process, drawn by Apple's Metal HUD, with no cross-process API for Unported
/// to read. The Metal HUD (enabled at launch) covers FPS on the game itself.
struct RunningGameHUD: View {
    let app: WindowsApp
    let startedAt: Date?
    var onShowLog: (() -> Void)? = nil
    var onForceQuit: (() -> Void)? = nil
    let onClose: () -> Void

    @State private var reader = SystemStatsReader()
    @State private var stats = SystemStats.empty
    @State private var now = Date()

    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, 16)
            VStack(alignment: .leading, spacing: 18) {
                thermalRow
                meter("CPU", fraction: stats.cpuFraction,
                      detail: String(localized: "\(Int(stats.cpuFraction * 100))%"), tint: load(stats.cpuFraction))
                meter("Memory", fraction: stats.memoryFraction,
                      detail: memoryDetail, tint: load(stats.memoryFraction))
                elapsedRow
            }
            footer
        }
        .padding(28)
        .frame(width: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
        .onAppear { stats = reader.sample() }
        .onReceive(tick) { _ in
            stats = reader.sample()
            now = Date()
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(app: app, artwork: TileArtwork.resolved(for: app), size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 18, weight: .semibold))
                Text("Running · system status").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    private var thermalRow: some View {
        HStack {
            Text("Thermal")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Label(thermalLabel, systemImage: "thermometer.medium")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(thermalColor)
                .labelStyle(.titleAndIcon)
        }
    }

    private func meter(_ title: LocalizedStringKey, fraction: Double, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(detail).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .monospacedDigit()
            }
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(tint)
        }
    }

    private var elapsedRow: some View {
        HStack {
            Text("Play Time")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(elapsed).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                .monospacedDigit()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("FPS is shown over the game (Metal HUD).")
                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            Spacer()
            if let onForceQuit {
                Button("Force Quit", role: .destructive, action: onForceQuit)
                    .buttonStyle(.bordered)
            }
            if let onShowLog {
                Button("Log…", action: onShowLog).buttonStyle(.bordered)
            }
            Button("Close", action: onClose).buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .padding(.top, 18)
    }

    // MARK: Derived

    private var memoryDetail: String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        return "\(f.string(fromByteCount: Int64(stats.memoryUsedBytes))) / \(f.string(fromByteCount: Int64(stats.memoryTotalBytes)))"
    }

    private var elapsed: String {
        guard let startedAt else { return "—" }
        let s = max(0, Int(now.timeIntervalSince(startedAt)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec)
                     : String(format: "%02d:%02d", m, sec)
    }

    /// Green → orange → red as a load fraction climbs.
    private func load(_ f: Double) -> Color {
        switch f {
        case ..<0.6:  return Theme.success
        case ..<0.85: return .orange
        default:      return .red
        }
    }

    private var thermalLabel: String {
        switch stats.thermal {
        case .nominal:  return String(localized: "Normal")
        case .fair:     return String(localized: "Moderate")
        case .serious:  return String(localized: "High")
        case .critical: return String(localized: "Critical")
        @unknown default: return "—"
        }
    }

    private var thermalColor: Color {
        switch stats.thermal {
        case .nominal:  return Theme.success
        case .fair:     return .yellow
        case .serious:  return .orange
        case .critical: return .red
        @unknown default: return Theme.textSecondary
        }
    }
}
