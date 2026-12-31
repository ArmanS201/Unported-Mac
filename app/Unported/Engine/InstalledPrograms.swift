// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Finds the programs a Windows installer put in its prefix.
enum InstalledPrograms {
    /// Launchable executables, most likely main program first: windowed programs before
    /// command line ones, then the largest. Everything on `C:` is searched except Windows
    /// itself: installers also use `AppData\Local` (per-user installs, which need no
    /// administrator) or their own folder at the root, not only `Program Files`.
    static func find(in prefix: URL) -> [URL] {
        let fm = FileManager.default
        let drive = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let roots = ((try? fm.contentsOfDirectory(at: drive, includingPropertiesForKeys: nil,
                                                  options: [.skipsHiddenFiles])) ?? [])
            .filter { !["windows", "programdata"].contains($0.lastPathComponent.lowercased()) }
        let skip = ["uninst", "unins000", "vcredist", "vc_redist", "dxsetup", "dotnet",
                    "redist", "setup", "crashpad", "crashhandler", "crashreport",
                    "webhelper", "notification_helper"]
        var found: [(url: URL, windowed: Bool, size: Int)] = []
        for root in roots {
            // Symbolic links (a user folder pointing to the Mac's own) are not followed.
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            var visited = 0
            for case let url as URL in en {
                visited += 1; if visited > 20000 { break }
                if url.lastPathComponent.lowercased() == "temp" { en.skipDescendants(); continue }
                guard url.pathExtension.lowercased() == "exe" else { continue }
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                if skip.contains(where: { name.contains($0) }) { continue }
                let header = header(of: url)
                if isWineBuiltin(header: header) { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                found.append((url, !isConsole(header: header), size))
            }
        }
        return found.sorted { a, b in
            if a.windowed != b.windowed { return a.windowed }
            if a.size != b.size { return a.size > b.size }
            return a.url.path < b.url.path
        }.map(\.url)
    }

    private static func header(of url: URL) -> [UInt8] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        return [UInt8]((try? file.read(upToCount: 4096)) ?? Data())
    }

    /// Wine writes this right after the DOS header of every program it ships in a new
    /// prefix (WordPad, Internet Explorer, Windows Media Player).
    static func isWineBuiltin(header: [UInt8]) -> Bool {
        header.dropFirst(0x40).starts(with: "Wine builtin DLL".utf8)
    }

    /// Whether the PE header asks for a console (`IMAGE_SUBSYSTEM_WINDOWS_CUI`). The field
    /// sits at the same place in 32-bit and 64-bit programs.
    static func isConsole(header: [UInt8]) -> Bool {
        guard header.count >= 0x40 else { return false }
        let pe = (0..<4).reduce(0) { $0 | Int(header[0x3C + $1]) << (8 * $1) }
        let subsystem = pe + 24 + 68
        guard subsystem + 1 < header.count else { return false }
        return header[subsystem] == 3 && header[subsystem + 1] == 0
    }
}
