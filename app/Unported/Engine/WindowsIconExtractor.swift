// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import AppKit

/// Extracts a Windows executable's embedded application icon by parsing the PE
/// resource tree natively — the same "read it out of the container" approach used for
/// Switch ROMs (see SwitchIconExtractor). macOS's `NSWorkspace.icon(forFile:)` only
/// returns a generic placeholder for `.exe`, so to show the real game icon on a tile we
/// walk the PE32/PE32+ `.rsrc` section: RT_GROUP_ICON → pick the largest image → the
/// matching RT_ICON → wrap it back into a one-image `.ico` that NSImage can decode.
///
/// Returns PNG data (re-encoded) of the best icon, or nil if the file carries none.
enum WindowsIconExtractor {
    // Resource type IDs (PE).
    private static let RT_ICON = 3
    private static let RT_GROUP_ICON = 14

    static func extractIconPNG(exePath: String) -> Data? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: exePath), options: .mappedIfSafe) else {
            return nil
        }
        let b = [UInt8](data)
        guard let (rsrcRaw, rsrcVA, dirStart) = resourceSection(b) else { return nil }
        let rsrc = ResourceReader(bytes: b, rsrcRaw: rsrcRaw, rsrcVA: rsrcVA, dirStart: dirStart)

        // 1) RT_GROUP_ICON → first group → its GRPICONDIR.
        guard let groupLeaf = rsrc.leaf(type: RT_GROUP_ICON),
              let group = rsrc.data(at: groupLeaf) else { return nil }
        guard let pick = bestGroupEntry(group) else { return nil }

        // 2) The RT_ICON whose resource id the group entry points at = the image bytes.
        guard let iconLeaf = rsrc.leaf(type: RT_ICON, id: pick.id),
              let image = rsrc.data(at: iconLeaf) else { return nil }

        // 3) Wrap that single image back into a .ico and let NSImage decode it.
        let ico = makeICO(width: pick.width, height: pick.height,
                          bitCount: pick.bitCount, image: image)
        guard let rep = NSImage(data: ico) else { return nil }
        return pngData(from: rep)
    }

    /// Extraction that never throws: tries the built-in native parser first, then
    /// falls back to the `wrestool`/`icotool` command-line utilities from GNU `icoutils`
    /// (e.g. installed via Homebrew `brew install icoutils`) when present, since those
    /// handle many PE resource layouts the native walker does not. Returns nil only if
    /// every available method fails.
    static func extractIconPNGWithFallback(exePath: String) -> Data? {
        if let native = extractIconPNG(exePath: exePath) { return native }
        // Native parser failed or file has no .rsrc → ask icoutils if it's installed.
        for name in ["wrestool", "icotool"] {
            guard let tool = Self.findTool(name) else { continue }
            if let viaTool = extractIconViaTool(tool: tool, name: name, exePath: exePath) {
                return viaTool
            }
        }
        return nil
    }

    /// Locates a utility on PATH (the tools may live in a non-standard prefix).
    private static func findTool(_ name: String) -> String? {
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
                          "/opt/homebrew/opt/icoutils/bin", "/opt/homebrew/opt/icoutils/sbin"]
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for dir in candidates + pathDirs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url.path }
        }
        return nil
    }

    /// Runs `wrestool -x` or `icotool (-x|-p)` and decodes the first icon it yields.
    private static func extractIconViaTool(tool: String, name: String, exePath: String) -> Data? {
        // wrestool: `wrestool -e -t 14 <exe>` extracts the RT_GROUP_ICON resources as
        // .ico files the tool writes into the current directory. We run it in a temp
        // dir so we can collect whatever it produced.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("unported_ico_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var args: [String]
        if name == "wrestool" {
            args = ["-e", "-t", "14", exePath]
        } else {
            args = ["-x", exePath]   // icotool: `icotool -x <file>` → writes .png for each image
        }
        guard runTool(tool, args: args, cwd: dir) else { return nil }

        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let ext = file.pathExtension.lowercased()
            guard ext == "png" || ext == "ico" else { continue }
            if let data = try? Data(contentsOf: file), !data.isEmpty,
               let rep = NSImage(data: data) {
                return pngData(from: rep)
            }
        }
        return nil
    }

    private static func runTool(_ tool: String, args: [String], cwd: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = cwd
        // Undrained pipes fill up (64 KB) and would block the tool forever.
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return false }
        return p.terminationStatus == 0
    }

    // MARK: PE section discovery

    /// Locates the `.rsrc` section: returns (file offset of its raw data, its virtual
    /// address, file offset of the top resource directory). nil if not a PE with `.rsrc`.
    private static func resourceSection(_ b: [UInt8]) -> (rsrcRaw: Int, rsrcVA: Int, dirStart: Int)? {
        func u16(_ o: Int) -> Int? { o + 2 <= b.count ? Int(b[o]) | Int(b[o+1]) << 8 : nil }
        func u32(_ o: Int) -> Int? {
            o + 4 <= b.count ? Int(b[o]) | Int(b[o+1]) << 8 | Int(b[o+2]) << 16 | Int(b[o+3]) << 24 : nil
        }
        // DOS header → e_lfanew → "PE\0\0".
        guard b.count > 0x40, b[0] == 0x4D, b[1] == 0x5A,          // "MZ"
              let peOff = u32(0x3C), peOff + 24 <= b.count,
              b[peOff] == 0x50, b[peOff+1] == 0x45, b[peOff+2] == 0, b[peOff+3] == 0  // "PE\0\0"
        else { return nil }

        let coff = peOff + 4
        guard let numSections = u16(coff + 2),
              let sizeOptional = u16(coff + 16) else { return nil }
        let sectionTable = coff + 20 + sizeOptional

        for i in 0..<numSections {
            let s = sectionTable + i * 40
            guard s + 40 <= b.count else { return nil }
            let name = String(bytes: b[s..<s+8].prefix { $0 != 0 }, encoding: .ascii) ?? ""
            if name == ".rsrc" {
                guard let va = u32(s + 12), let raw = u32(s + 20) else { return nil }
                return (raw, va, raw)   // top resource directory sits at the start of .rsrc
            }
        }
        return nil
    }

    // MARK: GRPICONDIR (pick the best image in a group)

    private struct GroupPick { let id: Int; let width: Int; let height: Int; let bitCount: Int }

    /// Parses a GRPICONDIR and returns the entry with the most pixels (ties → highest
    /// colour depth). Each entry is 14 bytes; width/height of 0 means 256.
    private static func bestGroupEntry(_ g: [UInt8]) -> GroupPick? {
        func u16(_ o: Int) -> Int { o + 2 <= g.count ? Int(g[o]) | Int(g[o+1]) << 8 : 0 }
        guard g.count >= 6 else { return nil }
        let count = u16(4)
        var best: GroupPick?
        for i in 0..<count {
            let e = 6 + i * 14
            guard e + 14 <= g.count else { break }
            let w = g[e] == 0 ? 256 : Int(g[e])
            let h = g[e+1] == 0 ? 256 : Int(g[e+1])
            let bitCount = u16(e + 6)
            let id = u16(e + 12)
            let cand = GroupPick(id: id, width: w, height: h, bitCount: bitCount)
            if best == nil || (w * h, bitCount) > (best!.width * best!.height, best!.bitCount) {
                best = cand
            }
        }
        return best
    }

    // MARK: Rebuild a .ico around one image

    /// A single-image ICO: ICONDIR (6) + one ICONDIRENTRY (16) + the raw image bytes
    /// (which may be PNG or a DIB — NSImage decodes both inside an ICO container).
    private static func makeICO(width: Int, height: Int, bitCount: Int, image: [UInt8]) -> Data {
        var d = Data()
        func u16(_ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int) { for s in 0..<4 { d.append(UInt8((v >> (8*s)) & 0xFF)) } }
        // ICONDIR
        u16(0); u16(1); u16(1)                       // reserved, type=icon, count=1
        // ICONDIRENTRY
        d.append(UInt8(width >= 256 ? 0 : width))
        d.append(UInt8(height >= 256 ? 0 : height))
        d.append(0); d.append(0)                     // colorCount, reserved
        u16(1); u16(bitCount)                         // planes, bitCount
        u32(image.count)                              // bytesInRes
        u32(6 + 16)                                   // imageOffset (after the two headers)
        d.append(contentsOf: image)
        return d
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Walks the PE resource directory tree. Offsets inside the tree are relative to the
/// start of `.rsrc`; a leaf's `OffsetToData` is an image RVA, so it converts back to a
/// file offset via the section's virtual address.
private struct ResourceReader {
    let bytes: [UInt8]
    let rsrcRaw: Int
    let rsrcVA: Int
    let dirStart: Int

    private func u16(_ o: Int) -> Int? { o + 2 <= bytes.count ? Int(bytes[o]) | Int(bytes[o+1]) << 8 : nil }
    private func u32(_ o: Int) -> Int? {
        o + 4 <= bytes.count ? Int(bytes[o]) | Int(bytes[o+1]) << 8 | Int(bytes[o+2]) << 16 | Int(bytes[o+3]) << 24 : nil
    }

    struct Leaf { let fileOffset: Int; let size: Int }

    /// Resolves type → (id|first) → (first language) → data entry. When `id` is nil the
    /// first entry at the type level is taken (the first icon group / icon).
    func leaf(type: Int, id: Int? = nil) -> Leaf? {
        guard let typeDir = subdirectory(at: dirStart, matchingID: type) else { return nil }
        let nameLevel: Int
        if let id {
            guard let d = subdirectory(at: typeDir, matchingID: id) else { return nil }
            nameLevel = d
        } else {
            guard let d = firstSubdirectory(at: typeDir) else { return nil }
            nameLevel = d
        }
        guard let langEntry = firstEntryOffset(at: nameLevel) else { return nil }
        // langEntry points at a data entry (high bit clear).
        guard let rva = u32(langEntry), let size = u32(langEntry + 4) else { return nil }
        return Leaf(fileOffset: rva - rsrcVA + rsrcRaw, size: size)
    }

    func data(at leaf: Leaf) -> [UInt8]? {
        guard leaf.fileOffset >= 0, leaf.fileOffset + leaf.size <= bytes.count else { return nil }
        return Array(bytes[leaf.fileOffset..<leaf.fileOffset + leaf.size])
    }

    // MARK: directory helpers

    /// Iterates a directory's entries; returns each (id, offsetField) pair.
    private func entries(at dirOffset: Int) -> [(id: Int, valueOffset: Int)] {
        guard let named = u16(dirOffset + 12), let ids = u16(dirOffset + 14) else { return [] }
        var out: [(Int, Int)] = []
        let total = named + ids
        for i in 0..<total {
            let e = dirOffset + 16 + i * 8
            guard let nameOrID = u32(e) else { break }
            out.append((nameOrID & 0x7FFFFFFF, e + 4))
        }
        return out
    }

    /// A subdirectory under `dirOffset` whose ID matches; resolves the high-bit subdir pointer.
    private func subdirectory(at dirOffset: Int, matchingID: Int) -> Int? {
        for (id, valueOffset) in entries(at: dirOffset) where id == matchingID {
            guard let v = u32(valueOffset), v & 0x80000000 != 0 else { return nil }
            return rsrcRaw + (v & 0x7FFFFFFF)
        }
        return nil
    }

    private func firstSubdirectory(at dirOffset: Int) -> Int? {
        guard let first = entries(at: dirOffset).first, let v = u32(first.valueOffset),
              v & 0x80000000 != 0 else { return nil }
        return rsrcRaw + (v & 0x7FFFFFFF)
    }

    /// The file offset of the first entry's data-entry struct (high bit clear → leaf).
    private func firstEntryOffset(at dirOffset: Int) -> Int? {
        guard let first = entries(at: dirOffset).first, let v = u32(first.valueOffset) else { return nil }
        // Could still be a subdirectory in malformed files; only accept a real leaf.
        guard v & 0x80000000 == 0 else { return nil }
        return rsrcRaw + v
    }
}
