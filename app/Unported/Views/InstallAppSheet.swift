// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "Install a Windows App" flow: drag (or pick) a Windows installer (setup.exe /
/// .msi), run it under Wine so it lays its program into a dedicated prefix, then let the
/// user choose which installed executable(s) to add to the library. The added entries
/// reuse the install prefix, so they launch with the registry + dependencies the
/// installer set up.
struct InstallAppSheet: View {
    @Environment(AppLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case pick                 // waiting for an installer
        case running              // installer running under Wine
        case choose               // pick which installed exe(s) to add
        case failed(String)
    }
    @State private var phase: Phase = .pick
    @State private var targeted = false
    @State private var lastLog = ""
    @State private var progress = 0.0
    @State private var prefixName = ""
    @State private var candidates: [URL] = []
    @State private var selected: Set<URL> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Install a Windows App")
                .font(.system(size: 22, weight: .semibold))
                .padding(.bottom, 6)
            Text(subtitle)
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 20)

            switch phase {
            case .pick:            dropZone
            case .running:         runningView
            case .choose:          chooseView
            case .failed(let msg): failedView(msg)
            }

            footer
        }
        .padding(30)
        .frame(width: 480)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
    }

    private var subtitle: String {
        switch phase {
        case .pick:    return String(localized: "Drag a Windows installer (setup .exe, .msi). Unported runs it under Wine, then you choose the program to add.")
        case .running: return String(localized: "Finish the setup assistant in the Windows window. This window will update when the installer closes.")
        case .choose:  return String(localized: "Installation is complete. Choose the program(s) to add to your library.")
        case .failed:  return String(localized: "Installation failed.")
        }
    }

    // MARK: Pick

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: targeted ? "arrow.down.circle.fill" : "arrow.down.app")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : Theme.textSecondary)
            Text(targeted ? "Release to Install" : "Drop an Installer Here")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(targeted ? Theme.accent : Theme.textPrimary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(RoundedRectangle(cornerRadius: 18)
            .fill(targeted ? Theme.accent.opacity(0.08) : Color.secondary.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 18)
            .strokeBorder(targeted ? Theme.accent : Theme.separator,
                          style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [6])))
        .contentShape(Rectangle())
        .onTapGesture { browse() }
        .dropDestination(for: URL.self) { urls, _ in
            if let url = urls.first(where: { ["exe", "msi"].contains($0.pathExtension.lowercased()) }) {
                start(installer: url); return true
            }
            return false
        } isTargeted: { targeted = $0 }
        .animation(.easeInOut(duration: 0.15), value: targeted)
    }

    // MARK: Running

    private var runningView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Installing…").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
            }
            if progress > 0 { ProgressView(value: progress) }
            if !lastLog.isEmpty {
                Text(lastLog).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    // MARK: Choose

    private var chooseView: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(candidates, id: \.self) { url in
                    candidateRow(url)
                }
            }
        }
        .frame(maxHeight: 240)
    }

    private func candidateRow(_ url: URL) -> some View {
        let isOn = selected.contains(url)
        return Button {
            if isOn { selected.remove(url) } else { selected.insert(url) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Theme.accent : Theme.textTertiary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(prettyName(url)).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text(url.lastPathComponent).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(isOn ? Theme.accent.opacity(0.10) : Color.secondary.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Failed

    private func failedView(_ msg: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(msg).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Spacer()
            Button(phase == .choose ? "Cancel" : "Close") { dismiss() }
                .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
            switch phase {
            case .pick:
                Button("Browse…") { browse() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
            case .choose:
                Button("Add") { addSelected() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .disabled(selected.isEmpty)
            default:
                EmptyView()
            }
        }
        .padding(.top, 18)
    }

    // MARK: Actions

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["exe", "msi"].compactMap { UTType(filenameExtension: $0) } + [.data]
        panel.prompt = String(localized: "Install")
        panel.message = String(localized: "Select a Windows installer (setup .exe or .msi)")
        if panel.runModal() == .OK, let url = panel.url { start(installer: url) }
    }

    private func start(installer: URL) {
        guard let env = library.environment else {
            phase = .failed(String(localized: "The engine is not set up.")); return
        }
        let base = installer.deletingPathExtension().lastPathComponent
        // Most installers are called setup.exe: a second one must not land in the
        // first game's prefix (and pick up its executables), so the name is made unique.
        let stem = "install_" + WindowsApp.sanitisedPrefixName(from: base)
        var candidate = stem
        var n = 2
        while FileManager.default.fileExists(atPath: AppLibrary.prefixesDir.appendingPathComponent(candidate).path) {
            candidate = "\(stem)_\(n)"; n += 1
        }
        prefixName = candidate
        phase = .running
        Task {
            let result = await WineRunner.shared.runInstaller(
                installer, env: env, prefixName: prefixName,
                log: { lastLog = $0 }, progress: { progress = $0 })
            switch result {
            case .failed(let msg):
                phase = .failed(msg)
            case .installed(let prefix):
                let exes = await Task.detached { WineRunner.installedExecutables(in: prefix) }.value
                if exes.isEmpty {
                    phase = .failed(String(localized: "No installed program was found. Add the executable manually with “Add App”."))
                } else {
                    candidates = exes
                    selected = [exes[0]]   // preselect the most likely (largest) one
                    phase = .choose
                }
            }
        }
    }

    private func addSelected() {
        for url in candidates where selected.contains(url) {
            let app = WindowsApp(name: prettyName(url), exePath: url.path,
                                 category: .game, prefixName: prefixName, platform: .windows)
            library.addApp(app)
        }
        dismiss()
    }

    private func prettyName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let pretty = base.replacingOccurrences(of: "_", with: " ")
        return pretty.isEmpty ? url.lastPathComponent : pretty
    }
}
