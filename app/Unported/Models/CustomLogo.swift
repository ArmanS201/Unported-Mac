// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The images chosen as tile logos. Unported keeps its own copy of each: a library entry
/// that only pointed at the chosen file (a screenshot on the Desktop…) lost its logo at
/// the next launch once that file was moved or deleted.
///
/// Foundation-only on purpose so `tests/run.sh` can exercise it.
enum CustomLogo {
    /// Copies the image at `path` into `dir` for the entry `id` and returns the copy's
    /// path. The entry's previous copy is removed. Returns `path` unchanged when it is
    /// already a copy, or when it can't be read or copied.
    ///
    /// Each copy gets a new name: decoded logos are cached by path.
    static func keep(_ path: String, for id: UUID, in dir: URL) -> String {
        let source = URL(fileURLWithPath: path)
        guard source.deletingLastPathComponent().standardizedFileURL.path != dir.standardizedFileURL.path,
              let image = try? Data(contentsOf: source) else { return path }
        let copy = dir.appendingPathComponent("\(id.uuidString)-\(UUID().uuidString.prefix(8))")
            .appendingPathExtension(source.pathExtension.lowercased())
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try image.write(to: copy, options: .atomic)
        } catch { return path }
        forget(id, in: dir, except: copy.lastPathComponent)
        return copy.path
    }

    /// Removes the copies kept for the entry `id`, never the image the user chose.
    static func forget(_ id: UUID, in dir: URL, except kept: String? = nil) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasPrefix(id.uuidString) && name != kept {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
