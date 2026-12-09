// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension UTType {
    static let unportedExtension = UTType(exportedAs: "io.github.armans201.unported.extension", conformingTo: .package)
}

/// The add sheet of "Outils": an extension is not a game or a Windows app, so it gets
/// its own sheet instead of `AddAppSheet`.
struct AddExtensionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (URL) -> Void

    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ajouter une extension")
                .font(.system(size: 22, weight: .semibold))
                .padding(.bottom, 6)
            Text("Glissez un fichier .unportedext, ou cliquez pour parcourir.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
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
            Image(systemName: targeted ? "arrow.down.circle.fill" : "puzzlepiece.extension")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : Theme.textSecondary)
            Text(targeted ? "Relâchez pour installer" : "Déposez une extension ici")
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
            guard let url = urls.first(where: {
                $0.pathExtension.lowercased() == ExtensionManifest.fileExtension
            }) else { return false }
            onPick(url); dismiss(); return true
        } isTargeted: { targeted = $0 }
        .animation(.easeInOut(duration: 0.15), value: targeted)
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.unportedExtension]
        panel.prompt = "Installer"
        panel.message = "Sélectionnez une extension Unported (.unportedext)"
        if panel.runModal() == .OK, let url = panel.url {
            onPick(url); dismiss()
        }
    }
}
