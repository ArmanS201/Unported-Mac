// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SidebarView: View {
    @Environment(AppLibrary.self) private var library
    @Binding var section: LibrarySection
    var engine: EngineManager
    var emulators: EmulatorManager = .shared
    /// Auto-detected Steam games (transient, not in `library.apps`). Included in the
    /// counts so the badges match what the grid actually shows.
    var steamGames: [WindowsApp] = []
    /// Switch games auto-detected in the user's Astris library (transient).
    var astrisGames: [WindowsApp] = []

    /// All library entries shown in the grid: manually-added apps + Steam games +
    /// Astris games (the latter de-duplicated against manually-added ones by ROM path,
    /// matching `LibraryView.visibleApps`).
    private var allApps: [WindowsApp] {
        let manualPaths = Set(library.apps.map(\.exePath))
        return library.apps + steamGames + astrisGames.filter { !manualPaths.contains($0.exePath) }
    }

    private var runningCount: Int { library.running.count }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $section) {
                Section("Library") {
                    row(.all, count: allApps.count)
                    row(.running, count: runningCount, dot: runningCount > 0)
                    row(.recent, count: nil)
                }
                Section("Categories") {
                    row(.pc, count: allApps.filter { $0.platform == .windows && $0.category == .game }.count)
                    row(.switchGames, count: allApps.filter { $0.platform == .nintendoSwitch }.count)
                    row(.retro, count: allApps.filter { $0.platform == .console }.count)
                    row(.tools, count: allApps.filter { $0.category == .tool }.count)
                }
                Section("Third-Party Apps") {
                    row(.steam, count: nil)
                    row(.astris, count: nil, dot: emulators.availableAstrisUpdate != nil, dotColor: Theme.accent)
                }
                Section("Settings") {
                    row(.updates, count: nil,
                        title: String(localized: "System"), symbol: "gearshape")
                    row(.controls, count: nil, title: String(localized: "Controls"), symbol: "gamecontroller.fill")
                }
            }
            .listStyle(.sidebar)

            statusFooter
        }
    }

    private func row(_ s: LibrarySection, count: Int?, dot: Bool = false,
                     dotColor: Color = Theme.success,
                     title: String? = nil, symbol: String? = nil) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(title ?? s.title)
                Spacer()
                if dot {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                }
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        } icon: {
            Image(systemName: symbol ?? s.symbol)
        }
        .tag(s)
    }

    private var systemDescription: String {
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = String(format: "macOS %d.%d", ver.majorVersion, ver.minorVersion)
        let chip = {
            var size = 0
            sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
            var buffer = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
            return String(cString: buffer)
        }()
        return "\(chip) · \(macOS)"
    }

    /// Wine configured but unable to start (x86_64 engine, Rosetta 2 missing).
    private var rosettaMissing: Bool {
        guard let wine = library.environment?.winePath else { return false }
        return !RosettaInstaller.shared.isInstalled && Rosetta.isNeeded(forExecutable: wine)
    }

    private var statusFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    let dot = rosettaMissing ? Theme.warning : Theme.success
                    Circle().fill(dot).frame(width: 6, height: 6)
                        .shadow(color: dot.opacity(0.6), radius: 3)
                    Text(rosettaMissing ? "Rosetta 2 Required" : "Engine Active")
                        .font(.system(size: 12, weight: .semibold))
                }
                .help(rosettaMissing ? Rosetta.missingMessage : "")
                Text(library.environment?.versionLine ?? String(localized: "Not configured"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textSecondary)
                Text(systemDescription)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textSecondary)
                if rosettaMissing {
                    RosettaInstallButton(compact: true).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
        }
        .padding(12)
    }
}
