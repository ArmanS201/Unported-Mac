// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Settings row for one platform's data folder: where it is, "Move…" to another
/// disk and "Move Back to Mac". One row per platform, each with its own location.
struct StorageMoveRow: View {
    let place: StoragePlace
    /// Row title ("Steam and Games Storage").
    let title: String
    /// A reason when the data is in use and must not move ("Quit Steam…"), else nil.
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
                    Text(external.map { url in
                        if let volume = DataStorage.volumeName(of: url) {
                            return String(localized: "On “\(volume)”: \(url.path)")
                        }
                        return String(localized: "On an external drive: \(url.path)")
                    } ?? String(localized: "On this Mac (app folder)."))
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if case .moving = state {
                    EmptyView()
                } else if external == nil {
                    Button("Move…") { Task { await moveOut() } }
                        .buttonStyle(.bordered)
                        .disabled(!place.hasPrefix)
                } else {
                    Button("Move Back to Mac") { confirmMoveBack = true }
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
                } else if external == nil && !place.hasPrefix {
                    // Why "Move…" is greyed out: nothing has been installed yet.
                    statusLine(String(localized: "Nothing to move yet: \(place.subject) is not installed."),
                               symbol: "info.circle", tint: Theme.textTertiary)
                } else {
                    Text("The chosen drive must be connected to use \(place.contents).")
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                }
            }
            if let group, group.isOffered {
                groupLine(group)
            }
        }
        .confirmationDialog("Move \(place.contents) back to this Mac?", isPresented: $confirmMoveBack,
                            titleVisibility: .visible) {
            Button("Move Back to Mac") { Task { await moveBack() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(capitalized(place.contents)) will be copied back to the Mac's drive, then deleted from the external drive.")
        }
    }

    private func moveOut() async {
        if let reason = busyReason() { state = .failed(reason); return }
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the drive or folder that will hold \(place.contents) (a “\(place.folderName)” folder will be created there).")
        panel.prompt = String(localized: "Move Here")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // The panel is modal: something may have started while it was open.
        if let reason = busyReason() { state = .failed(reason); return }
        state = .moving(0, String(localized: "Copying…"))
        do {
            let dest = try await place.moveToExternal(into: folder) { p in
                Task { @MainActor in state = .moving(p, String(localized: "Copying…")) }
            }
            state = .done(String(localized: "\(place.subject) is now on “\(DataStorage.volumeName(of: dest) ?? dest.path)”."))
        } catch {
            state = .failed((error as? DataStorage.StorageError)?.text ?? error.localizedDescription)
        }
        refresh += 1
    }

    private func moveBack() async {
        if let reason = busyReason() { state = .failed(reason); return }
        state = .moving(0, String(localized: "Moving back to the Mac…"))
        do {
            try await place.moveBackToInternal { p in
                Task { @MainActor in state = .moving(p, String(localized: "Moving back to the Mac…")) }
            }
            state = .done(String(localized: "\(place.subject) is back on this Mac."))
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
                Text(group.commonFolder.map { String(localized: "They are all in \($0.path).") }
                     ?? String(localized: "One folder for all of them: “\(group.folderNames)” will be created there."))
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if case .moving = state {
                EmptyView()
            } else {
                Button("Move All…") { Task { await moveGroup(group) } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.top, 6)
    }

    private func moveGroup(_ group: StorageGroup) async {
        if let reason = group.busyReason() { state = .failed(reason); return }
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the drive or folder that will hold \(group.contents) (folders “\(group.folderNames)”).")
        panel.prompt = String(localized: "Move Here")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if let reason = group.busyReason() { state = .failed(reason); return }
        let places = group.places
        state = .moving(0, String(localized: "Checking available space…"))
        do {
            try await DataStorage.moveTogether(places, into: folder) { i, p in
                let label = String(localized: "\(places[i].subject): moving (\(i + 1) of \(places.count))…")
                Task { @MainActor in state = .moving(p, label) }
            }
            state = .done(String(localized: "Everything is now in “\(folder.path)”."))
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

/// Several platforms moved together into one folder ("Move All…").
struct StorageGroup {
    let places: [StoragePlace]
    /// "Steam and … in the same place".
    let title: String
    /// For the folder panel: "Steam and its games, …".
    let contents: String
    /// A reason when one of them is in use, else nil.
    let busyReason: @MainActor () -> String?

    /// "Unported Steam”, “…".
    var folderNames: String { places.map(\.folderName).joined(separator: "”, “") }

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
