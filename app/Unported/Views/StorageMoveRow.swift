// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Settings row for one platform's data folder: where it is, "Déplacer…" to another
/// disk and "Ramener sur le Mac". One row per platform, each with its own location.
struct StorageMoveRow: View {
    let place: StoragePlace
    /// Row title ("Stockage de Steam et des jeux").
    let title: String
    /// A reason when the data is in use and must not move ("Quittez Steam…"), else nil.
    let busyReason: @MainActor () -> String?
    /// Optional "move every platform at once" line (several platforms into one folder).
    var group: StorageGroup? = nil

    @State private var state: MoveState = .idle
    @State private var confirmMoveBack = false
    @State private var refresh = 0     // re-reads the location after a move

    enum MoveState: Equatable { case idle, moving(Double, String), done(String), failed(String) }

    var body: some View {
        let _ = refresh
        let external = place.externalLocation
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Text(external.map { "Sur « \(DataStorage.volumeName(of: $0) ?? "disque externe") » : \($0.path)" }
                         ?? "Sur ce Mac (dossier de l'app).")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if case .moving = state {
                    EmptyView()
                } else if external == nil {
                    Button("Déplacer…") { Task { await moveOut() } }
                        .buttonStyle(.bordered)
                        .disabled(!place.hasPrefix)
                } else {
                    Button("Ramener sur le Mac") { confirmMoveBack = true }
                        .buttonStyle(.bordered)
                }
            }
            switch state {
            case .moving(let p, let label):
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    ProgressView(value: p)
                }
            case .done(let msg):
                statusLine(msg, symbol: "checkmark.circle.fill", tint: Theme.success)
            case .failed(let msg):
                statusLine(msg, symbol: "exclamationmark.triangle.fill", tint: .orange)
            case .idle:
                if external != nil && !place.isAvailable {
                    statusLine(place.unavailableMessage, symbol: "externaldrive.badge.xmark", tint: .orange)
                } else {
                    Text("Le disque choisi devra être branché pour utiliser \(place.contents).")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                }
            }
            if let group, group.isOffered {
                groupLine(group)
            }
        }
        .confirmationDialog("Ramener \(place.contents) sur ce Mac ?", isPresented: $confirmMoveBack,
                            titleVisibility: .visible) {
            Button("Ramener sur le Mac") { Task { await moveBack() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("\(capitalized(place.contents)) seront recopiés sur le disque du Mac puis supprimés du disque externe.")
        }
    }

    private func moveOut() async {
        if let reason = busyReason() { state = .failed(reason); return }
        let panel = NSOpenPanel()
        panel.message = "Choisissez le disque ou dossier qui accueillera \(place.contents) (un dossier « \(place.folderName) » y sera créé)."
        panel.prompt = "Déplacer ici"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // The panel is modal: something may have started while it was open.
        if let reason = busyReason() { state = .failed(reason); return }
        state = .moving(0, "Copie en cours…")
        do {
            let dest = try await place.moveToExternal(into: folder) { p in
                Task { @MainActor in state = .moving(p, "Copie en cours…") }
            }
            state = .done("\(place.subject) est maintenant sur « \(DataStorage.volumeName(of: dest) ?? dest.path) ».")
        } catch {
            state = .failed((error as? DataStorage.StorageError)?.text ?? error.localizedDescription)
        }
        refresh += 1
    }

    private func moveBack() async {
        if let reason = busyReason() { state = .failed(reason); return }
        state = .moving(0, "Retour sur le Mac en cours…")
        do {
            try await place.moveBackToInternal { p in
                Task { @MainActor in state = .moving(p, "Retour sur le Mac en cours…") }
            }
            state = .done("\(place.subject) est de retour sur ce Mac.")
        } catch {
            state = .failed((error as? DataStorage.StorageError)?.text ?? error.localizedDescription)
        }
        refresh += 1
    }

    // MARK: Every platform at once

    private func groupLine(_ group: StorageGroup) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                Text(group.commonFolder.map { "Les deux sont dans \($0.path)." }
                     ?? "Un seul dossier pour les deux : « \(group.folderNames) » y seront créés.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if case .moving = state {
                EmptyView()
            } else {
                Button("Déplacer les deux…") { Task { await moveGroup(group) } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.top, 6)
    }

    private func moveGroup(_ group: StorageGroup) async {
        if let reason = group.busyReason() { state = .failed(reason); return }
        let panel = NSOpenPanel()
        panel.message = "Choisissez le disque ou dossier qui accueillera \(group.contents) (dossiers « \(group.folderNames) »)."
        panel.prompt = "Déplacer ici"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if let reason = group.busyReason() { state = .failed(reason); return }
        let places = group.places
        state = .moving(0, "Vérification de la place disponible…")
        do {
            try await DataStorage.moveTogether(places, into: folder) { i, p in
                let label = "\(places[i].subject) : déplacement en cours (\(i + 1)/\(places.count))…"
                Task { @MainActor in state = .moving(p, label) }
            }
            state = .done("\(group.title.replacingOccurrences(of: " au même endroit", with: "")) sont maintenant dans « \(folder.path) ».")
        } catch {
            state = .failed((error as? DataStorage.StorageError)?.text ?? error.localizedDescription)
        }
        refresh += 1
    }

    private func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private func statusLine(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(tint)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Several platforms moved together into one folder ("Déplacer les deux…").
struct StorageGroup {
    let places: [StoragePlace]
    /// "Steam et … au même endroit".
    let title: String
    /// For the folder panel: "Steam et ses jeux, …".
    let contents: String
    /// A reason when one of them is in use, else nil.
    let busyReason: @MainActor () -> String?

    /// "Unported Steam » et « …".
    var folderNames: String { places.map(\.folderName).joined(separator: " » et « ") }

    /// Offered once every platform has something to move (or already moved).
    var isOffered: Bool { places.count > 1 && places.allSatisfy { $0.isExternal || $0.hasPrefix } }

    /// The folder holding all of them, when they are already together.
    var commonFolder: URL? {
        let parents = places.compactMap { $0.externalLocation?.deletingLastPathComponent() }
        guard parents.count == places.count, let first = parents.first,
              parents.allSatisfy({ DataStorage.samePath($0, first) }) else { return nil }
        return first
    }
}
