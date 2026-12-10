// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Adds the one missing export that stops the current Steam client from starting on
/// Apple's Game Porting Toolkit.
///
/// GPTK is pinned to wine 7.7, whose `kernelbase.dll` does not export
/// `QueryUnbiasedInterruptTimePrecise`. The Steam client shipped from 29 August 2026
/// (build 1785799196, CEF/Chrome 126) loads `api-ms-win-core-realtime-l1-1-1.dll` —
/// which Wine resolves to `kernelbase.dll` — looks that function up, and calls `CHECK`
/// when it comes back null. `steamwebhelper.exe` then kills itself with an `int3`
/// before spawning a single renderer, and Steam relaunches it every 10 seconds forever.
///
/// The fix is to give kernelbase the export, forwarded to `ntdll.RtlQueryUnbiasedInterruptTime`
/// (same calling convention, same 100 ns units; its extra `BOOLEAN` return is ignored).
/// Everything else about the engine is untouched, so D3DMetal keeps rendering Steam's
/// UI exactly as before.
///
/// Two workarounds were tried first and both failed, which is why the patch lives here
/// rather than outside the binary: a drop-in `api-ms-win-core-realtime-l1-1-1.dll`
/// (Wine resolves api-set names in `find_dll_file` before any file lookup, and no
/// `WINEDLLOVERRIDES` value changes that), and running Steam on a modern upstream Wine
/// (the crash goes away, but with no D3DMetal the Steam window renders solid black).
enum KernelBasePatch {
    static let exportName = "QueryUnbiasedInterruptTimePrecise"
    static let forwarderTarget = "ntdll.RtlQueryUnbiasedInterruptTime"

    struct PatchError: Error { let text: String }

    /// `<engine>/wine/lib/wine/x86_64-windows/kernelbase.dll` for a given `wine64` path.
    static func kernelBaseURL(forWineAt winePath: String) -> URL {
        URL(fileURLWithPath: winePath)          // …/wine/bin/wine64
            .deletingLastPathComponent()        // …/wine/bin
            .deletingLastPathComponent()        // …/wine
            .appendingPathComponent("lib/wine/x86_64-windows/kernelbase.dll")
    }

    /// True when the export is already there. Cheap substring scan — the name only
    /// appears in the export table we write, never in the stock binary.
    static func isPatched(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let needle = exportName.data(using: .ascii) else { return false }
        return data.range(of: needle) != nil
    }

    /// Patches the engine's kernelbase in place if needed, keeping a `.unported-backup`
    /// beside it. Idempotent and safe to call before every Steam launch. Returns true
    /// if the binary now carries the export.
    @discardableResult
    static func ensure(forWineAt winePath: String) -> Bool {
        let url = kernelBaseURL(forWineAt: winePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        if isPatched(url) { return true }
        do {
            let original = try Data(contentsOf: url)
            let patched = try addForwarderExport(to: original)
            let backup = URL(fileURLWithPath: url.path + ".unported-backup")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? original.write(to: backup, options: .atomic)
            }
            // Atomic (new inode): a game already running on this engine keeps its
            // mapped copy of the old DLL instead of faulting on a truncated file.
            try patched.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: PE surgery

    /// Rebuilds the export tables of a PE32+ image with one extra forwarder entry.
    ///
    /// The `IMAGE_EXPORT_DIRECTORY` deliberately stays at its original RVA and only its
    /// declared *size* grows, to reach the end of the section we append. That detail is
    /// load-bearing: the loader recognises a forwarder by testing whether the export's
    /// RVA falls inside `[directory, directory + size)`, and kernelbase is full of
    /// forwarders into ntdll whose strings live in the original `.edata`. Moving the
    /// directory into the new section pushed every one of them out of that window, so
    /// Wine handed callers the address of a text string and died on an execute page
    /// fault (observed). Widening the window is safe: real code exports all live in
    /// `.text`, well below `.edata`, so none of them is misread as a forwarder.
    static func addForwarderExport(to input: Data) throws -> Data {
        var d = [UInt8](input)

        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
        func u32(_ o: Int) -> Int {
            Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24
        }
        func put32(_ o: Int, _ v: Int) {
            d[o] = UInt8(v & 0xff); d[o + 1] = UInt8((v >> 8) & 0xff)
            d[o + 2] = UInt8((v >> 16) & 0xff); d[o + 3] = UInt8((v >> 24) & 0xff)
        }
        func le32(_ v: Int) -> [UInt8] {
            [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]
        }
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func align(_ v: Int, _ a: Int) -> Int { a == 0 ? v : (v + a - 1) / a * a }

        guard d.count > 0x40 else { throw PatchError(text: String(localized: "File too short.")) }
        let pe = u32(0x3C)
        guard pe + 24 < d.count, d[pe] == 0x50, d[pe + 1] == 0x45 else {
            throw PatchError(text: String(localized: "PE signature missing."))
        }
        let nsec = u16(pe + 6)
        let optSize = u16(pe + 20)
        let opt = pe + 24
        guard u16(opt) == 0x20b else { throw PatchError(text: String(localized: "Not a PE32+ image.")) }

        let sectionAlign = u32(opt + 32)
        let fileAlign = u32(opt + 36)
        let sizeOfHeaders = u32(opt + 60)
        let dataDir = opt + 112                  // DataDirectory[0] = export
        let expRVA = u32(dataDir)
        let sections = pe + 24 + optSize

        struct Section { let va: Int, vsz: Int, raw: Int, rsz: Int }
        let secs: [Section] = (0..<nsec).map { i in
            let o = sections + i * 40
            return Section(va: u32(o + 12), vsz: u32(o + 8), raw: u32(o + 20), rsz: u32(o + 16))
        }
        func offset(_ rva: Int) throws -> Int {
            for s in secs where s.va <= rva && rva < s.va + max(s.vsz, s.rsz) {
                return s.raw + (rva - s.va)
            }
            throw PatchError(text: String(localized: "RVA outside of sections."))
        }
        func string(_ rva: Int) throws -> String {
            var o = try offset(rva)
            var bytes: [UInt8] = []
            while o < d.count, d[o] != 0 { bytes.append(d[o]); o += 1 }
            return String(decoding: bytes, as: UTF8.self)
        }

        // Existing export directory.
        let eo = try offset(expRVA)
        let nFunc = u32(eo + 20), nName = u32(eo + 24)
        let afRVA = u32(eo + 28), anRVA = u32(eo + 32), aoRVA = u32(eo + 36)
        let afOff = try offset(afRVA), anOff = try offset(anRVA), aoOff = try offset(aoRVA)
        let funcs = (0..<nFunc).map { u32(afOff + $0 * 4) }
        let nameRVAs = (0..<nName).map { u32(anOff + $0 * 4) }
        let ordinals = (0..<nName).map { u16(aoOff + $0 * 2) }
        let names = try nameRVAs.map { try string($0) }
        if names.contains(exportName) { return input }

        // Room for one more section header?
        let firstRaw = secs.map(\.raw).filter { $0 > 0 }.min() ?? sizeOfHeaders
        guard sections + (nsec + 1) * 40 <= min(sizeOfHeaders, firstRaw) else {
            throw PatchError(text: String(localized: "No room for a section header."))
        }

        let last = secs[nsec - 1]
        let newVA = align(last.va + max(last.vsz, last.rsz), sectionAlign)
        let newRaw = align(d.count, fileAlign)
        d.append(contentsOf: [UInt8](repeating: 0, count: newRaw - d.count))

        // Build the appended blob: forwarder string, new name, then the three tables.
        var blob: [UInt8] = []
        func append(_ bytes: [UInt8]) -> Int {
            let rva = newVA + blob.count
            blob.append(contentsOf: bytes)
            return rva
        }
        let fwdRVA = append(Array(forwarderTarget.utf8) + [0])
        let nameRVA = append(Array(exportName.utf8) + [0])
        while blob.count % 4 != 0 { blob.append(0) }

        let newFuncs = funcs + [fwdRVA]
        // AddressOfNames must stay sorted by name: the loader binary-searches it.
        var entries = zip(names, zip(nameRVAs, ordinals)).map { ($0, $1.0, Int($1.1)) }
        entries.append((exportName, nameRVA, nFunc))
        entries.sort { $0.0 < $1.0 }

        let af = append(newFuncs.flatMap(le32))
        let an = append(entries.flatMap { le32($0.1) })
        let ao = append(entries.flatMap { le16($0.2) })
        while blob.count % 4 != 0 { blob.append(0) }

        // Point the untouched directory at the new tables.
        put32(eo + 20, newFuncs.count)
        put32(eo + 24, entries.count)
        put32(eo + 28, af)
        put32(eo + 32, an)
        put32(eo + 36, ao)

        let rawSize = align(blob.count, fileAlign)
        d.append(contentsOf: blob)
        d.append(contentsOf: [UInt8](repeating: 0, count: rawSize - blob.count))

        // New section header: read-only initialized data.
        let so = sections + nsec * 40
        let name: [UInt8] = Array(".wexp".utf8) + [0, 0, 0]
        for (i, b) in name.enumerated() { d[so + i] = b }
        put32(so + 8, blob.count)      // VirtualSize
        put32(so + 12, newVA)          // VirtualAddress
        put32(so + 16, rawSize)        // SizeOfRawData
        put32(so + 20, newRaw)         // PointerToRawData
        put32(so + 24, 0); put32(so + 28, 0)
        d[so + 32] = 0; d[so + 33] = 0; d[so + 34] = 0; d[so + 35] = 0
        put32(so + 36, 0x40000040)     // MEM_READ | CNT_INITIALIZED_DATA

        d[pe + 6] = UInt8((nsec + 1) & 0xff)
        d[pe + 7] = UInt8(((nsec + 1) >> 8) & 0xff)
        put32(opt + 56, align(newVA + blob.count, sectionAlign))   // SizeOfImage
        put32(dataDir, expRVA)                                     // directory stays put
        put32(dataDir + 4, newVA + blob.count - expRVA)            // …its size grows

        return Data(d)
    }
}
