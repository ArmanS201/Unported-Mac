// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CommonCrypto

/// Extracts a Switch game's icon (a JPEG) straight from its ROM, the way Astris/Ryujinx
/// (via LibHac) does — no online fetch, no cached file from Astris (it keeps none on
/// disk). Pipeline: open the container (XCI/HFS0 or NSP/PFS0) → find the Control NCA →
/// decrypt its header (AES-128-XTS, header_key) → decrypt the key area (AES-ECB,
/// key_area_key_application_<keygen>) → decrypt the RomFS section (AES-CTR) → read the
/// RomFS file table → return the `icon_*.dat` bytes.
///
/// Needs the user's keys (`prod.keys`) — the same ones Astris uses, so they're provably
/// sufficient. Reads only the few hundred KB of the Control NCA, never the whole (multi-GB)
/// ROM. Returns nil (caller falls back to the initials tile) on any unsupported case:
/// a missing key, a Control NCA that uses title-key crypto (rights id set — not seen in
/// practice for control content), or a parse mismatch. Pure / off-main-actor safe.
enum SwitchIconExtractor {

    // MARK: Keys

    struct Keys: Sendable {
        let headerKey: [UInt8]                       // 32 bytes → AES-128-XTS (key1|key2)
        let keyAreaKeyApplication: [Int: [UInt8]]    // generation index → 16-byte KEK

        /// Parses a Ryujinx-style `prod.keys` (`name = hex` lines).
        static func load(from url: URL) -> Keys? {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            var map: [String: [UInt8]] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                map[parts[0].lowercased()] = hex(parts[1])
            }
            guard let hk = map["header_key"], hk.count == 32 else { return nil }
            var keks: [Int: [UInt8]] = [:]
            for gen in 0...31 {
                if let k = map[String(format: "key_area_key_application_%02x", gen)] { keks[gen] = k }
            }
            return Keys(headerKey: hk, keyAreaKeyApplication: keks)
        }
    }

    static func hex(_ s: String) -> [UInt8] {
        var out: [UInt8] = []; var it = Substring(s.lowercased())
        while it.count >= 2 { out.append(UInt8(it.prefix(2), radix: 16) ?? 0); it = it.dropFirst(2) }
        return out
    }

    // MARK: AES primitives

    private static func aesEcb(_ input: [UInt8], key: [UInt8], encrypt: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count); var moved = 0
        _ = key.withUnsafeBytes { kp in input.withUnsafeBytes { ip in
            CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode), kp.baseAddress, key.count, nil,
                    ip.baseAddress, input.count, &out, out.count, &moved)
        }}
        return out
    }

    /// Multiply the XTS tweak by α in GF(2^128) (little-endian byte representation).
    private static func gfMulAlpha(_ t: inout [UInt8]) {
        var carry: UInt8 = 0
        for i in 0..<16 { let nc = t[i] >> 7; t[i] = (t[i] << 1) | carry; carry = nc }
        if carry != 0 { t[0] ^= 0x87 }
    }

    /// AES-128-XTS decrypt with Nintendo's convention: 0x200-byte sectors, the sector
    /// number as a 16-byte BIG-ENDIAN tweak seed (the deviation from IEEE XTS).
    private static func xtsDecrypt(_ data: [UInt8], key1: [UInt8], key2: [UInt8], firstSector: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count)
        let sectors = data.count / 0x200
        for s in 0..<sectors {
            var seed = [UInt8](repeating: 0, count: 16)
            var n = UInt64(firstSector + s); var idx = 15
            while n > 0 { seed[idx] = UInt8(n & 0xff); n >>= 8; idx -= 1 }
            var tweak = aesEcb(seed, key: key2, encrypt: true)
            let base = s * 0x200; var o = 0
            while o < 0x200 {
                var blk = Array(data[base+o..<base+o+16])
                for i in 0..<16 { blk[i] ^= tweak[i] }
                var dec = aesEcb(blk, key: key1, encrypt: false)
                for i in 0..<16 { dec[i] ^= tweak[i]; out[base+o+i] = dec[i] }
                gfMulAlpha(&tweak); o += 16
            }
        }
        return out
    }

    /// AES-128-CTR decrypt. The counter is `sectionCtr(8) || (physOffset >> 4, 8 BE)`,
    /// where physOffset is the byte offset inside the NCA.
    private static func ctrDecrypt(_ data: [UInt8], key: [UInt8], sectionCtr: [UInt8], physBase: UInt64) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count); var off = 0
        while off < data.count {
            var ctr = [UInt8](repeating: 0, count: 16)
            for i in 0..<8 { ctr[i] = sectionCtr[i] }
            var p = (physBase + UInt64(off)) >> 4
            for i in 0..<8 { ctr[15-i] = UInt8(p & 0xff); p >>= 8 }
            let ks = aesEcb(ctr, key: key, encrypt: true)
            let n = min(16, data.count - off)
            for i in 0..<n { out[off+i] = data[off+i] ^ ks[i] }
            off += 16
        }
        return out
    }

    // MARK: Little-endian readers

    private static func u32(_ d: [UInt8], _ o: Int) -> UInt32 {
        UInt32(d[o]) | UInt32(d[o+1])<<8 | UInt32(d[o+2])<<16 | UInt32(d[o+3])<<24
    }
    private static func u64(_ d: [UInt8], _ o: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | UInt64(d[o+$1]) << (8*$1) }
    }

    // MARK: Container (XCI / NSP) → NCA list

    private struct NCA { let offset: UInt64; let size: UInt64; let isNCA: Bool }

    /// Lists the NCAs (absolute file offset + size) in an XCI or NSP. For XCI we descend
    /// the root HFS0 into its "secure" partition; for NSP we read the single PFS0.
    private static func listNCAs(_ fh: FileHandle) -> [NCA] {
        func read(_ o: UInt64, _ l: Int) -> [UInt8] {
            // `readData(ofLength:)` raises an uncatchable ObjC exception on I/O errors
            // (ROM volume ejected mid-scan); the throwing API just fails.
            guard l >= 0, (try? fh.seek(toOffset: o)) != nil, let d = try? fh.read(upToCount: l) else { return [] }
            return [UInt8](d)
        }

        let head = read(0, 0x200)
        if head.count >= 0x104, String(bytes: head[0x100..<0x104], encoding: .ascii) == "HEAD" {
            // XCI: root HFS0 at 0x130 → "secure" partition → inner HFS0 of NCAs.
            let root = parseHFS0(read: read, base: u64(head, 0x130))
            guard let secure = root.first(where: { $0.name == "secure" }) else { return [] }
            return parseHFS0(read: read, base: secure.offset)
                .filter { $0.name.hasSuffix(".nca") }
                .map { NCA(offset: $0.offset, size: $0.size, isNCA: true) }
        }
        if head.count >= 4, String(bytes: head[0..<4], encoding: .ascii) == "PFS0" {
            return parsePFS0(read: read, base: 0)
                .filter { $0.name.hasSuffix(".nca") }
                .map { NCA(offset: $0.offset, size: $0.size, isNCA: true) }
        }
        return []
    }

    private struct Node { let name: String; let offset: UInt64; let size: UInt64 }

    private static func parseHFS0(read: (UInt64, Int) -> [UInt8], base: UInt64) -> [Node] {
        let h = read(base, 0x10)
        guard h.count >= 0x10, String(bytes: h[0..<4], encoding: .ascii) == "HFS0" else { return [] }
        let count = Int(u32(h, 4)); let strSz = Int(u32(h, 8))
        // A corrupt header must not make us read gigabytes: real partitions hold a
        // handful of entries and a few KB of names.
        guard count <= 0x10000, strSz <= 0x100000 else { return [] }
        let ents = read(base + 0x10, count * 0x40)
        let strs = read(base + 0x10 + UInt64(count * 0x40), strSz)
        let dataStart = base + 0x10 + UInt64(count * 0x40) + UInt64(strSz)
        guard ents.count == count * 0x40 else { return [] }
        return (0..<count).compactMap { i in
            let b = i * 0x40
            let off = u64(ents, b); let size = u64(ents, b + 8); let no = Int(u32(ents, b + 0x10))
            return Node(name: cstring(strs, no), offset: dataStart + off, size: size)
        }
    }

    private static func parsePFS0(read: (UInt64, Int) -> [UInt8], base: UInt64) -> [Node] {
        let h = read(base, 0x10)
        guard h.count >= 0x10, String(bytes: h[0..<4], encoding: .ascii) == "PFS0" else { return [] }
        let count = Int(u32(h, 4)); let strSz = Int(u32(h, 8))
        guard count <= 0x10000, strSz <= 0x100000 else { return [] }
        let ents = read(base + 0x10, count * 0x18)
        let strs = read(base + 0x10 + UInt64(count * 0x18), strSz)
        let dataStart = base + 0x10 + UInt64(count * 0x18) + UInt64(strSz)
        guard ents.count == count * 0x18 else { return [] }
        return (0..<count).compactMap { i in
            let b = i * 0x18
            let off = u64(ents, b); let size = u64(ents, b + 8); let no = Int(u32(ents, b + 0x10))
            return Node(name: cstring(strs, no), offset: dataStart + off, size: size)
        }
    }

    private static func cstring(_ d: [UInt8], _ start: Int) -> String {
        var bytes: [UInt8] = []; var j = start
        while j < d.count, d[j] != 0 { bytes.append(d[j]); j += 1 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    // MARK: Public entry point

    /// Returns the JPEG bytes of the game's icon, or nil if it can't be produced.
    static func extractIcon(romPath: String, keys: Keys) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: romPath) else { return nil }
        defer { try? fh.close() }
        func read(_ o: UInt64, _ l: Int) -> [UInt8] {
            // `readData(ofLength:)` raises an uncatchable ObjC exception on I/O errors
            // (ROM volume ejected mid-scan); the throwing API just fails.
            guard l >= 0, (try? fh.seek(toOffset: o)) != nil, let d = try? fh.read(upToCount: l) else { return [] }
            return [UInt8](d)
        }

        let key1 = Array(keys.headerKey[0..<16]); let key2 = Array(keys.headerKey[16..<32])

        // Find a Control NCA (content type 2) and read its decrypted 0xC00 header.
        var control: (offset: UInt64, header: [UInt8])?
        for nca in listNCAs(fh) {
            let enc = read(nca.offset, 0xC00)
            guard enc.count == 0xC00 else { continue }
            let h = xtsDecrypt(enc, key1: key1, key2: key2, firstSector: 0)
            guard String(bytes: h[0x200..<0x204], encoding: .ascii) == "NCA3", h[0x205] == 2 else { continue }
            control = (nca.offset, h); break
        }
        guard let (ncaOffset, H) = control else { return nil }

        // Control NCAs use key-area crypto in practice; bail (→ initials) on title-key.
        if !H[0x230..<0x240].allSatisfy({ $0 == 0 }) { return nil }

        // Body AES-CTR key = key area entry 2, decrypted with key_area_key_application_<gen>.
        var gen = Int(max(H[0x206], H[0x220])); if gen > 0 { gen -= 1 }
        guard let kek = keys.keyAreaKeyApplication[gen] else { return nil }
        let bodyKey = aesEcb(Array(H[0x320..<0x330]), key: kek, encrypt: false)   // key area index 2 @0x300+0x20

        // Locate the RomFS section (FS header with an IVFC superblock).
        var sectionStart: UInt64 = 0, ivfcDataOffset: UInt64 = 0
        var sectionCtr = [UInt8](repeating: 0, count: 8)
        var found = false
        for i in 0..<4 {
            let se = 0x240 + i * 0x10
            let startMedia = u32(H, se); let endMedia = u32(H, se + 4)
            if startMedia == 0 && endMedia == 0 { continue }
            let fsh = 0x400 + i * 0x200
            guard String(bytes: H[fsh+0x08..<fsh+0x0C], encoding: .ascii) == "IVFC" else { continue }
            let raw = Array(H[fsh+0x140..<fsh+0x148])
            for k in 0..<8 { sectionCtr[k] = raw[7-k] }
            var bestSize: UInt64 = 0
            for lvl in 0..<6 {
                let lb = fsh + 0x08 + 0x10 + lvl * 0x18
                let lo = u64(H, lb); let hs = u64(H, lb + 8)
                if hs > bestSize { bestSize = hs; ivfcDataOffset = lo }
            }
            sectionStart = UInt64(startMedia) * 0x200
            found = true; break
        }
        guard found else { return nil }

        let romfsPhys = sectionStart + ivfcDataOffset
        // Decrypt an arbitrary NCA range (CTR), handling 16-byte alignment.
        func decryptRange(_ physOffset: UInt64, _ len: Int) -> [UInt8] {
            guard len > 0 else { return [] }
            let aligned = physOffset & ~UInt64(0xf)
            let delta = Int(physOffset - aligned)
            let total = (delta + len + 15) & ~15
            let enc = read(ncaOffset + aligned, total)
            guard enc.count == total else { return [] }
            let dec = ctrDecrypt(enc, key: bodyKey, sectionCtr: sectionCtr, physBase: aligned)
            return Array(dec[delta..<min(delta+len, dec.count)])
        }

        let rh = decryptRange(romfsPhys, 0x50)
        guard rh.count == 0x50 else { return nil }
        let fileMetaOff = u64(rh, 0x38), fileMetaSize = u64(rh, 0x40), dataOff = u64(rh, 0x48)
        guard fileMetaSize > 0, fileMetaSize < 1_000_000 else { return nil }

        let fmt = decryptRange(romfsPhys + fileMetaOff, Int(fileMetaSize))
        var p = 0
        var best: (off: UInt64, size: UInt64)?       // prefer AmericanEnglish, else any icon_*
        var preferred = false
        while p + 0x20 <= fmt.count {
            let dOff = u64(fmt, p + 0x08), dSize = u64(fmt, p + 0x10), nameLen = Int(u32(fmt, p + 0x1C))
            guard nameLen > 0, p + 0x20 + nameLen <= fmt.count else { break }
            let name = String(bytes: fmt[p+0x20..<p+0x20+nameLen], encoding: .utf8) ?? ""
            let lower = name.lowercased()
            if lower.hasPrefix("icon") {
                if lower.contains("americanenglish") { best = (dOff, dSize); preferred = true }
                else if !preferred, best == nil { best = (dOff, dSize) }
            }
            p += (0x20 + nameLen + 3) & ~3
        }
        guard let icon = best, icon.size > 0, icon.size < 8_000_000 else { return nil }
        let bytes = decryptRange(romfsPhys + dataOff + icon.off, Int(icon.size))
        // Sanity: must look like a JPEG.
        guard bytes.count >= 3, bytes[0] == 0xff, bytes[1] == 0xd8, bytes[2] == 0xff else { return nil }
        return Data(bytes)
    }
}
