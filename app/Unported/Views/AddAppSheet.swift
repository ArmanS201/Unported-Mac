// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AddAppSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (URL) -> Void

    @State private var targeted = false
    @State private var showFormats = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ajouter une application")
                .font(.system(size: 22, weight: .semibold))
                .padding(.bottom, 6)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Glissez une app Windows ou un jeu console / Switch, ou cliquez pour parcourir.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Button { showFormats.toggle() } label: {
                    Image(systemName: "info.circle").font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .help("Voir les formats pris en charge")
                .popover(isPresented: $showFormats, arrowEdge: .bottom) { formatsPopover }
            }
            .padding(.bottom, 22)

            dropZone

            HStack {
                Spacer()
                Button("Annuler") { dismiss() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                Button("Parcourir mon Mac") { browse() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
            .padding(.top, 18)
        }
        .padding(30)
        .frame(width: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rXl))
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: targeted ? "arrow.down.circle.fill" : "folder")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : Theme.textSecondary)
            Text(targeted ? "Relâchez pour ajouter" : "Déposez un jeu ou une app ici")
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
            if let url = urls.first(where: {
                let ext = $0.pathExtension.lowercased()
                return WindowsApp.supportedExtensions.contains(ext) || ext == ExtensionManifest.fileExtension
            }) {
                onAdd(url); dismiss(); return true
            }
            return false
        } isTargeted: { targeted = $0 }
        .animation(.easeInOut(duration: 0.15), value: targeted)
    }

    /// Supported formats, grouped by platform. Built from the model's extension sets
    /// so it never drifts from what the drop/browse paths actually accept.
    private var formatsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Formats pris en charge")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            formatRow("Windows", WindowsApp.windowsExtensions)
            formatRow("Console", WindowsApp.consoleExtensions)
            formatRow("Nintendo Switch", WindowsApp.nintendoSwitchExtensions)
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func formatRow(_ label: String, _ exts: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(exts.sorted().map { ".\($0)" }.joined(separator: ", "))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let types = WindowsApp.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        // `.data` alone leaves a package such as a .unportedext greyed out.
        panel.allowedContentTypes = types + [.data, .unportedExtension]
        panel.prompt = "Ajouter"
        panel.message = "Sélectionnez une app Windows ou un jeu console / Switch"
        if panel.runModal() == .OK, let url = panel.url {
            onAdd(url); dismiss()
        }
    }
}
