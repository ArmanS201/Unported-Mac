// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A big data folder of the app that can live on another disk: the Steam prefix
/// (Steam client, installed games, saves, 100+ GB). One setting per platform.
///
/// The folder keeps its usual path (`Prefixes/steam`), which becomes a
/// symbolic link to `<chosen folder>/<folderName>`. Every code path that builds that
/// path therefore keeps working unchanged; the only new rule is "don't touch it while
/// the disk holding it is unplugged" (`isAvailable`).
///
/// Moves are copy-then-switch: the data is copied with `ditto`, the copy is checked
/// (same number of files), and only then is the link switched and the old copy
/// deleted. If anything fails, the original stays where it was.
///
/// Foundation-only on purpose so `tests/run.sh` can exercise it on a fake prefix.
struct StoragePlace: Sendable {
    /// The folder's usual path in Application Support (a link once moved).
    let path: URL
    /// Folder created inside the location the user picks ("Unported Steam").
    let folderName: String
    /// Sentence subject in messages ("Steam").
    let subject: String
    /// What the folder holds, for messages ("Steam et ses jeux").
    let contents: String

    /// True when the folder lives on another disk (its usual path is a symlink).
    var isExternal: Bool { externalLocation != nil }

    /// Where the folder really is, when external.
    var externalLocation: URL? {
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path.path) else { return nil }
        return URL(fileURLWithPath: dest, isDirectory: true)
    }

    /// False only when the folder is external and its disk isn't connected.
    var isAvailable: Bool {
        guard let dest = externalLocation else { return true }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dest.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// A Wine prefix is there, so there is something to move.
    var hasPrefix: Bool {
        FileManager.default.fileExists(atPath: path.appendingPathComponent("system.reg").path)
    }

    /// Message for an action refused because the disk is missing.
    var unavailableMessage: String {
        if let disk = externalLocation.flatMap({ DataStorage.volumeName(of: $0) }) {
            return String(localized: "The drive “\(disk)” that holds \(contents) is not connected. Plug it in, then try again.")
        }
        return String(localized: "The external drive that holds \(contents) is not connected. Plug it in, then try again.")
    }

    // MARK: Moves

    /// Moves the folder into `<folder>/<folderName>` and leaves a symlink behind.
    /// `progress` gets 0…1 while copying. Returns the new location.
    @discardableResult
    func moveToExternal(into folder: URL,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        guard !isExternal else { throw DataStorage.StorageError(text: String(localized: "\(subject) is already on another drive.")) }
        guard hasPrefix else { throw DataStorage.StorageError(text: String(localized: "Nothing to move yet: the prefix has not been created.")) }
        let dest = folder.appendingPathComponent(folderName, isDirectory: true)
        guard !fm.fileExists(atPath: dest.path) else {
            throw DataStorage.StorageError(text: String(localized: "“\(dest.path)” already exists. Choose another location or delete that folder."))
        }
        try await DataStorage.copyVerified(from: path, to: dest, progress: progress)

        // Switch: old folder aside, symlink in place, then delete the old copy.
        let aside = path.deletingLastPathComponent()
            .appendingPathComponent(path.lastPathComponent + ".moving-out", isDirectory: true)
        try fm.moveItem(at: path, to: aside)
        do {
            try fm.createSymbolicLink(at: path, withDestinationURL: dest)
        } catch {
            try? fm.moveItem(at: aside, to: path)     // undo
            throw error
        }
        await DataStorage.removeInBackground(aside)
        return dest
    }

    /// Where the data really is: the external folder once moved, else the usual path.
    var location: URL { externalLocation ?? path }

    /// Deletes the folder for good, wherever it is (this Mac or another disk), and the
    /// link left at the usual path. Refused while its disk is unplugged, so a missing
    /// disk is never taken for "nothing left to delete".
    func remove() async throws {
        let fm = FileManager.default
        guard isAvailable else { throw DataStorage.StorageError(text: unavailableMessage) }
        let external = isExternal
        let target = location
        // Renamed first (instant): the usual path is free at once, and a delete that
        // stops halfway never looks like a usable folder.
        let trash = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).removing-\(UUID().uuidString)", isDirectory: true)
        if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: trash) }
        if external { try fm.removeItem(at: path) }     // the link itself
        guard fm.fileExists(atPath: trash.path) else { return }
        try await Task.detached(priority: .utility) { try FileManager.default.removeItem(at: trash) }.value
    }

    /// Where the folder lands when moved into `folder`.
    func destination(in folder: URL) -> URL { folder.appendingPathComponent(folderName, isDirectory: true) }

    /// Already in `<folder>/<folderName>`.
    func isAlready(in folder: URL) -> Bool {
        guard let location = externalLocation else { return false }
        return DataStorage.samePath(location, destination(in: folder))
    }

    /// Moves the folder into `<folder>/<folderName>` wherever it is now: from the Mac
    /// (`moveToExternal`) or from another disk. On the same volume it is a rename, else a
    /// verified copy; the link is switched atomically and the old copy deleted last.
    @discardableResult
    func relocate(into folder: URL,
                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        guard let source = externalLocation else { return try await moveToExternal(into: folder, progress: progress) }
        let dest = destination(in: folder)
        if isAlready(in: folder) { progress(1); return dest }
        guard isAvailable else { throw DataStorage.StorageError(text: unavailableMessage) }
        guard !fm.fileExists(atPath: dest.path) else {
            throw DataStorage.StorageError(text: String(localized: "“\(dest.path)” already exists. Choose another location or delete that folder."))
        }
        let renamed = DataStorage.sameVolume(source, folder)
        if renamed {
            try fm.moveItem(at: source, to: dest)
        } else {
            try await DataStorage.copyVerified(from: source, to: dest, progress: progress)
        }
        // Switch: a new link next to the old one, renamed over it (atomic).
        let newLink = path.deletingLastPathComponent()
            .appendingPathComponent(path.lastPathComponent + ".new-link")
        try? fm.removeItem(at: newLink)
        do {
            try fm.createSymbolicLink(at: newLink, withDestinationURL: dest)
            guard rename(newLink.path, path.path) == 0 else {
                throw DataStorage.StorageError(text: String(localized: "Could not update the link (\(errno)). Nothing was moved."))
            }
        } catch {
            try? fm.removeItem(at: newLink)
            if renamed { try? fm.moveItem(at: dest, to: source) } else { try? fm.removeItem(at: dest) }   // undo
            throw error
        }
        if !renamed { await DataStorage.removeInBackground(source) }
        progress(1)
        return dest
    }

    /// Brings the folder back from the external disk to its normal place.
    func moveBackToInternal(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let fm = FileManager.default
        guard let source = externalLocation else { throw DataStorage.StorageError(text: String(localized: "\(subject) is already on this Mac.")) }
        guard isAvailable else { throw DataStorage.StorageError(text: unavailableMessage) }
        let incoming = path.deletingLastPathComponent()
            .appendingPathComponent(path.lastPathComponent + ".moving-in", isDirectory: true)
        try? fm.removeItem(at: incoming)
        try await DataStorage.copyVerified(from: source, to: incoming, progress: progress)

        try fm.removeItem(at: path)                   // the symlink only
        do {
            try fm.moveItem(at: incoming, to: path)
        } catch {
            try? fm.createSymbolicLink(at: path, withDestinationURL: source)   // undo
            throw error
        }
        await DataStorage.removeInBackground(source)
    }
}

/// Copy, size and space helpers shared by every `StoragePlace`.
enum DataStorage {
    struct StorageError: Error, Equatable { let text: String }

    /// Volume name shown in the UI ("Games SSD"), or nil if not mounted.
    static func volumeName(of url: URL) -> String? {
        if url.path.hasPrefix("/Volumes/") {
            return url.pathComponents.count > 2 ? url.pathComponents[2] : nil
        }
        return (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName
    }

    /// `ditto` copy (keeps symlinks, permissions, xattrs) into `dest.partial`, checked
    /// for space first and for completeness after, then renamed to `dest`.
    static func copyVerified(from source: URL, to dest: URL,
                             progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let partial = URL(fileURLWithPath: dest.path + ".partial", isDirectory: true)
        try? fm.removeItem(at: partial)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

        let (size, count) = await Task.detached(priority: .userInitiated) { tally(source) }.value
        let free = freeSpace(at: dest.deletingLastPathComponent())
        guard free > size + 2_000_000_000 else {
            throw StorageError(text: String(localized: "Not enough space: \(gb(size)) needed, \(gb(free)) available."))
        }

        let destParent = dest.deletingLastPathComponent()
        let startFree = free
        let watcher = Task.detached {
            while !Task.isCancelled {
                let written = Double(max(0, startFree - freeSpace(at: destParent)))
                progress(min(0.99, size > 0 ? written / Double(size) : 0))
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { watcher.cancel() }

        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = [source.path, partial.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else {
            try? fm.removeItem(at: partial)
            throw StorageError(text: String(localized: "The copy failed (ditto code \(status)). Nothing was moved."))
        }
        let copied = await Task.detached(priority: .userInitiated) { tally(partial) }.value
        guard copied.count == count else {
            try? fm.removeItem(at: partial)
            throw StorageError(text: String(localized: "Incomplete copy (\(copied.count) of \(count) files). Nothing was moved."))
        }
        try fm.moveItem(at: partial, to: dest)
        progress(1)
    }

    /// Total allocated size and number of entries (files, folders, links), without
    /// following symlinks (dosdevices points at "/" and elsewhere).
    static func tally(_ root: URL) -> (size: Int64, count: Int) {
        var size: Int64 = 0, count = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                       options: [], errorHandler: { _, _ in true }) else { return (0, 0) }
        for case let url as URL in en {
            count += 1
            if let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true {
                size += Int64(v.totalFileAllocatedSize ?? 0)
            }
        }
        return (size, count)
    }

    static func freeSpace(at url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                  .volumeAvailableCapacityKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? Int64(v?.volumeAvailableCapacity ?? 0)
    }

    /// The move already succeeded at this point; a leftover old copy is only wasted space.
    static func removeInBackground(_ url: URL) async {
        await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }.value
    }

    static func gb(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Both on the same volume (a move is then a rename, no copy).
    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        guard let ka = ka as? NSObject, let kb else { return false }
        return ka.isEqual(kb)
    }

    // MARK: Several platforms at once

    /// What a grouped move does for one platform.
    enum GroupStep: Equatable { case alreadyThere, nothingYet, move }

    /// Checks everything before anything moves: a disk unplugged, a folder already in the
    /// way, not enough space for the copies (renames on the same volume need none).
    static func planTogether(_ places: [StoragePlace], into folder: URL) throws -> [GroupStep] {
        let fm = FileManager.default
        var needed: Int64 = 0
        var steps: [GroupStep] = []
        for place in places {
            if place.isAlready(in: folder) { steps.append(.alreadyThere); continue }
            if !place.isExternal && !place.hasPrefix { steps.append(.nothingYet); continue }
            if !place.isAvailable { throw StorageError(text: place.unavailableMessage) }
            let dest = place.destination(in: folder)
            guard !fm.fileExists(atPath: dest.path) else {
                throw StorageError(text: String(localized: "“\(dest.path)” already exists. Choose another location or delete that folder."))
            }
            let source = place.externalLocation ?? place.path
            if !sameVolume(source, folder) { needed += tally(source).size + 2_000_000_000 }
            steps.append(.move)
        }
        let free = freeSpace(at: folder)
        guard needed == 0 || free > needed else {
            throw StorageError(text: String(localized: "Not enough space for all of them: \(gb(needed)) needed, \(gb(free)) available. Nothing was moved."))
        }
        return steps
    }

    /// Moves every platform into `<folder>/<its folderName>`, one after the other.
    /// `progress` gets (index of the platform, 0…1). If one fails after others moved,
    /// the error says which ones did.
    @discardableResult
    static func moveTogether(_ places: [StoragePlace], into folder: URL,
                             progress: @escaping @Sendable (Int, Double) -> Void = { _, _ in }) async throws -> [GroupStep] {
        let steps = try await Task.detached(priority: .userInitiated) { try planTogether(places, into: folder) }.value
        var moved: [String] = []
        for (i, place) in places.enumerated() where steps[i] == .move {
            do {
                try await place.relocate(into: folder) { progress(i, $0) }
                moved.append(place.subject)
            } catch {
                let text = (error as? StorageError)?.text ?? error.localizedDescription
                guard !moved.isEmpty else { throw StorageError(text: text) }
                let done = ListFormatter.localizedString(byJoining: moved)
                throw StorageError(text: String(localized: "\(done) moved, but not \(place.subject): \(text)"))
            }
        }
        return steps
    }

}
