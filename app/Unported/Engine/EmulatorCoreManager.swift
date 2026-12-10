// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import CryptoKit

/// One downloadable libretro core: dylib URL + which ROM extensions it handles.
struct LibretroCoreSpec: Identifiable, Equatable {
    let id: String
    let displayName: String
    /// Systems the core covers (shown in UI).
    let systemsLabel: String
    /// Where the .dylib lives. Libretro ships .dylib.zip files; we download and
    /// unzip a single .dylib out.
    let archiveURL: URL
    /// ROM extensions this core can load.
    let extensions: Set<String>
    /// Optional hardcoded SHA-256 of the unzipped dylib. Libretro nightly builds
    /// rotate the hash daily, so this is nil for buildbot cores; integrity is then
    /// enforced by trust-on-first-use (see EmulatorCoreManager.verifyOrPin). Set
    /// this once cores are mirrored to a stable release (like EngineManager).
    let pinnedHash: String?
    /// Core options forced at load (e.g. selecting a software renderer for cores
    /// that default to a GPU path this software-only frontend can't drive).
    var variableOverrides: [String: String] = [:]
    /// When true, the runner brings up a Vulkan (MoltenVK) context and offers it
    /// to the core for hardware rendering. Stage-4 scaffolding; no core enables
    /// it yet (the HW frame display is unfinished — see VulkanContext).
    var prefersHardwareRender = false

    var dylibName: String { "\(id)_libretro.dylib" }
}

/// Downloads and stores libretro cores under
/// `~/Library/Application Support/Unported/Cores/<id>/`. Each core is a single
/// `.dylib` we open at runtime with LibretroCore. The frontend (this app) never
/// statically links a core, which keeps Unported clear of any core's GPL contagion.
@MainActor
@Observable
final class EmulatorCoreManager {
    static let shared = EmulatorCoreManager()

    enum Phase: Equatable {
        case idle
        case downloading(Double)   // 0…1
        case extracting
        case ready
        case failed(String)
    }
    var phase: Phase = .idle

    // MARK: Catalogue

    /// mGBA — Mozilla 2.0 license (NOT GPL). Covers Game Boy / Game Boy Color /
    /// Game Boy Advance. Chosen as the validation core for phase 1: small,
    /// stable, no licensing constraints on the frontend.
    static let mgba = LibretroCoreSpec(
        id: "mgba",
        displayName: "mGBA",
        systemsLabel: "Game Boy · Game Boy Color · Game Boy Advance",
        // Libretro buildbot publishes nightly per-platform zips.
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mgba_libretro.dylib.zip")!,
        extensions: ["gb", "gbc", "gba"],
        pinnedHash: nil)

    /// Mesen — MIT license. Covers NES and Famicom (and SNES/GB/PCE/etc.,
    /// but we only enable NES here to avoid two cores claiming the same
    /// extension; mGBA handles GB/GBC, Snes9x handles SNES below).
    static let mesen = LibretroCoreSpec(
        id: "mesen",
        displayName: "Mesen",
        systemsLabel: "NES · Famicom",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mesen_libretro.dylib.zip")!,
        extensions: ["nes", "fds", "unf"],
        pinnedHash: nil)

    /// Snes9x — non-commercial license (close to free, but watch redistribution
    /// terms for any commercial work). Covers SNES / Super Famicom.
    static let snes9x = LibretroCoreSpec(
        id: "snes9x",
        displayName: "Snes9x",
        systemsLabel: "Super Nintendo · Super Famicom",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/snes9x_libretro.dylib.zip")!,
        extensions: ["sfc", "smc"],
        pinnedHash: nil)

    /// Genesis Plus GX — covers the whole 8/16-bit Sega cartridge line in one
    /// software-rendered core (no BIOS for cartridge games). License: Genesis
    /// Plus GX (free, non-commercial redistribution). We restrict its extensions
    /// to the Sega systems so it never collides with mGBA's GB/GBC handling.
    static let genesisPlusGX = LibretroCoreSpec(
        id: "genesis_plus_gx",
        displayName: "Genesis Plus GX",
        systemsLabel: "Mega Drive / Genesis · Master System · Game Gear · SG-1000",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/genesis_plus_gx_libretro.dylib.zip")!,
        extensions: ["gen", "md", "smd", "sms", "gg", "sg"],
        pinnedHash: nil)

    /// Beetle PCE Fast — NEC PC Engine / TurboGrafx-16 (HuCard cartridges; CD
    /// would need a BIOS, which we don't ship). License: GPLv2 (loaded via dlopen,
    /// so it doesn't taint the frontend).
    static let pceFast = LibretroCoreSpec(
        id: "mednafen_pce_fast",
        displayName: "Beetle PCE Fast",
        systemsLabel: "PC Engine · TurboGrafx-16",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mednafen_pce_fast_libretro.dylib.zip")!,
        extensions: ["pce"],
        pinnedHash: nil)

    /// Stella — Atari 2600. License: GPLv2.
    static let stella = LibretroCoreSpec(
        id: "stella2014",
        displayName: "Stella",
        systemsLabel: "Atari 2600",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/stella2014_libretro.dylib.zip")!,
        extensions: ["a26"],
        pinnedHash: nil)

    /// Beetle WonderSwan — Bandai WonderSwan / Color. License: GPLv2.
    static let wonderSwan = LibretroCoreSpec(
        id: "mednafen_wswan",
        displayName: "Beetle WonderSwan",
        systemsLabel: "WonderSwan · WonderSwan Color",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mednafen_wswan_libretro.dylib.zip")!,
        extensions: ["ws", "wsc"],
        pinnedHash: nil)

    /// Beetle NeoPop — SNK Neo Geo Pocket / Color. License: GPLv2.
    static let neoGeoPocket = LibretroCoreSpec(
        id: "mednafen_ngp",
        displayName: "Beetle NeoPop",
        systemsLabel: "Neo Geo Pocket · Color",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mednafen_ngp_libretro.dylib.zip")!,
        extensions: ["ngp", "ngc"],
        pinnedHash: nil)

    /// Beetle VB — Nintendo Virtual Boy. License: GPLv2.
    static let virtualBoy = LibretroCoreSpec(
        id: "mednafen_vb",
        displayName: "Beetle VB",
        systemsLabel: "Virtual Boy",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/mednafen_vb_libretro.dylib.zip")!,
        extensions: ["vb"],
        pinnedHash: nil)

    /// ParaLLEl N64 — Nintendo 64 on the GPU. Selects the paraLLEl-RDP renderer
    /// (Vulkan), so it runs through our Vulkan→Metal HW-render path on the Apple
    /// GPU. The core supplies its own device-negotiation interface, so it creates
    /// the VkDevice with the features paraLLEl-RDP needs. Needs a gamepad for the
    /// analog stick. License: GPLv2.
    ///
    /// STATUS: armed but unverified end-to-end. If the screen stays black, the
    /// likely fixes are (a) blit the core's frame into a frontend-owned, Metal-
    /// exportable VkImage before display, and (b) real multi-buffer fence sync —
    /// both need testing against this core with an N64 ROM (stage 6b).
    static let parallelN64 = LibretroCoreSpec(
        id: "parallel_n64",
        displayName: "ParaLLEl N64",
        systemsLabel: "Nintendo 64 (GPU / Vulkan)",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/parallel_n64_libretro.dylib.zip")!,
        extensions: ["n64", "z64", "v64"],
        pinnedHash: nil,
        variableOverrides: ["parallel-n64-gfxplugin": "parallel"],
        prefersHardwareRender: true)

    /// melonDS — Nintendo DS. We force the software renderer (no OpenGL). The two
    /// screens come back stacked in one framebuffer; touch is driven by the mouse
    /// over the bottom screen. License: GPLv3.
    static let melonDS = LibretroCoreSpec(
        id: "melonds",
        displayName: "melonDS",
        systemsLabel: "Nintendo DS",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/melonds_libretro.dylib.zip")!,
        extensions: ["nds"],
        pinnedHash: nil,
        variableOverrides: ["melonds_opengl_renderer": "disabled"])

    /// Handy — Atari Lynx (software-rendered). Replaces the former OpenEmu fallback so
    /// Lynx runs in-app like every other retro system. Note: many Lynx titles need the
    /// Lynx boot ROM (`lynxboot.img`) placed in the System dir to start — consistent
    /// with our other BIOS-dependent systems. License: zlib.
    static let handy = LibretroCoreSpec(
        id: "handy",
        displayName: "Handy",
        systemsLabel: "Atari Lynx",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/handy_libretro.dylib.zip")!,
        extensions: ["lnx"],
        pinnedHash: nil)

    /// PCSX-ReARMed — Sony PlayStation (PS1). Software-rendered (the "NEON" path is
    /// CPU-SIMD, not GPU) so it runs through the normal CPU-framebuffer pipeline — no
    /// Vulkan. Ships an HLE BIOS, so many games boot with no setup; a real PS1 BIOS
    /// (e.g. scph5501.bin) dropped in the System dir improves compatibility. Replaces
    /// the standalone DuckStation.app so PS1 runs in-app. Disc loading uses
    /// need_fullpath (our loadGame already passes the path). License: GPLv2.
    static let pcsxReARMed = LibretroCoreSpec(
        id: "pcsx_rearmed",
        displayName: "PCSX-ReARMed",
        systemsLabel: "PlayStation (PS1)",
        archiveURL: URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/pcsx_rearmed_libretro.dylib.zip")!,
        extensions: ["cue", "bin", "img", "chd", "pbp", "mdf", "ccd", "m3u", "toc"],
        pinnedHash: nil)

    static let allCores: [LibretroCoreSpec] = [
        mgba, mesen, snes9x,
        genesisPlusGX, pceFast, stella, wonderSwan, neoGeoPocket, virtualBoy,
        parallelN64, melonDS, handy, pcsxReARMed,
    ]

    /// First core that can load this ROM extension.
    static func core(forExtension ext: String) -> LibretroCoreSpec? {
        let e = ext.lowercased()
        return allCores.first { $0.extensions.contains(e) }
    }

    // MARK: Locations

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported", isDirectory: true)
    }
    static var coresDir: URL { supportDir.appendingPathComponent("Cores", isDirectory: true) }
    static var systemDir: URL { supportDir.appendingPathComponent("System", isDirectory: true) }
    static var savesDir: URL { supportDir.appendingPathComponent("Saves", isDirectory: true) }

    static func installDir(for spec: LibretroCoreSpec) -> URL {
        coresDir.appendingPathComponent(spec.id, isDirectory: true)
    }
    static func dylibURL(for spec: LibretroCoreSpec) -> URL {
        installDir(for: spec).appendingPathComponent(spec.dylibName)
    }
    static func isInstalled(_ spec: LibretroCoreSpec) -> Bool {
        FileManager.default.fileExists(atPath: dylibURL(for: spec).path)
    }

    // MARK: Install

    private struct CoreError: Error { let text: String }

    /// Make sure the core is on disk (downloading on first use). Returns the
    /// dylib URL, or nil on failure (`phase` carries the message).
    func ensure(_ spec: LibretroCoreSpec) async -> URL? {
        do {
            // Already on disk: still verify integrity before handing it to dlopen.
            if Self.isInstalled(spec) {
                try await verifyOrPin(spec)
                phase = .ready
                return Self.dylibURL(for: spec)
            }
            phase = .downloading(0)
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(spec.id)-\(UUID().uuidString).zip")
            try await download(from: spec.archiveURL, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }

            phase = .extracting
            try await extractDylib(from: tmp, to: Self.installDir(for: spec),
                                   expectedName: spec.dylibName)

            guard Self.isInstalled(spec) else {
                throw CoreError(text: String(localized: "\(spec.displayName) not found after extraction."))
            }
            // Graduated code-signature gate (parity with MoltenVK / the native
            // emulators): refuse only a *tampered* signature; an unsigned nightly
            // core is allowed (TOFU pin below tracks later changes). This is the one
            // check TOFU can't do on the blind first download — it rejects a core
            // that arrived with a broken signature before we dlopen it into our
            // own process.
            let verdict = await CodeSigning.verifyDylib(at: Self.dylibURL(for: spec))
            if verdict.shouldRefuse {
                throw CoreError(text: String(localized: "\(spec.displayName): invalid code signature (the binary may have been tampered with). Loading refused (security)."))
            }
            // URLSession marks every downloaded file with com.apple.quarantine.
            // dlopen will refuse a quarantined unsigned dylib at first launch,
            // so we strip the flag — the binary's authenticity is then anchored
            // by the SHA-256 integrity check below (pinned, or trust-on-first-use).
            await dequarantine(Self.dylibURL(for: spec))
            try await verifyOrPin(spec)
            phase = .ready
            return Self.dylibURL(for: spec)
        } catch {
            phase = .failed((error as? CoreError)?.text ?? error.localizedDescription)
            return nil
        }
    }

    // MARK: Integrity (SHA-256 pinning)
    //
    // A libretro core is native code we dlopen into our own process, so a
    // tampered dylib runs with the app's privileges. We anchor trust on the
    // binary's hash:
    //   • If the spec carries a hardcoded `pinnedHash`, the dylib MUST match it.
    //   • Otherwise trust-on-first-use: record the hash on first install, then
    //     refuse to load if the on-disk bytes ever change (the buildbot ships
    //     nightly cores whose hash rotates, so a fixed pin isn't workable yet —
    //     TOFU still catches post-install tampering/corruption).

    private static var pinsURL: URL { supportDir.appendingPathComponent("core_pins.json") }

    private static func loadPins() -> [String: String] {
        guard let data = try? Data(contentsOf: pinsURL),
              let pins = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return pins
    }
    private static func savePins(_ pins: [String: String]) {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(pins) {
            try? data.write(to: pinsURL, options: .atomic)
        }
    }

    /// SHA-256 of the installed dylib, computed off the main actor.
    private func sha256OfDylib(_ spec: LibretroCoreSpec) async -> String? {
        let path = Self.dylibURL(for: spec).path
        return await Task.detached(priority: .userInitiated) { () -> String? in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Enforce the pinned hash, or record/verify the trust-on-first-use pin.
    private func verifyOrPin(_ spec: LibretroCoreSpec) async throws {
        guard let hash = await sha256OfDylib(spec) else {
            throw CoreError(text: String(localized: "Could not verify the integrity of \(spec.displayName)."))
        }
        var pins = Self.loadPins()
        if let pinned = spec.pinnedHash {
            guard hash == pinned else {
                throw CoreError(text: String(localized: "\(spec.displayName): digest does not match the known pin. Loading refused (security)."))
            }
        } else if let known = pins[spec.id] {
            guard hash == known else {
                throw CoreError(text: String(localized: "\(spec.displayName): the binary has changed since it was installed (security). Delete the core to reinstall it cleanly."))
            }
        } else {
            pins[spec.id] = hash          // trust on first use
            Self.savePins(pins)
        }
    }

    // MARK: Steps

    private func download(from url: URL, to dest: URL) async throws {
        let (stream, continuation) = AsyncStream<DownloadEvent>.makeStream()
        let delegate = DownloadDelegate(destination: dest, continuation: continuation)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.downloadTask(with: url).resume()

        for await event in stream {
            switch event {
            case .progress(let p): phase = .downloading(p)
            case .finished:        session.finishTasksAndInvalidate(); return
            case .failed(let m):   session.invalidateAndCancel(); throw CoreError(text: m)
            }
        }
        // The stream ends without an event only when this task was cancelled.
        session.invalidateAndCancel()
        throw CoreError(text: String(localized: "Download interrupted."))
    }

    /// Unzip a single .dylib out of the libretro archive into `dir`. The archive
    /// contains exactly one file named like `<id>_libretro.dylib`, so we extract
    /// flat and then verify the expected name is there.
    /// Recursively strip com.apple.quarantine. Best-effort; failures are silent.
    private func dequarantine(_ url: URL) async {
        let path = url.path
        _ = try? await Task.detached(priority: .utility) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            p.arguments = ["-dr", "com.apple.quarantine", path]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
    }

    private func extractDylib(from archive: URL, to dir: URL, expectedName: String) async throws {
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archivePath = archive.path, dirPath = dir.path
        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            p.arguments = ["-o", "-q", archivePath, "-d", dirPath]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else { throw CoreError(text: String(localized: "Extraction failed (unzip code \(status)).")) }
        // Some libretro builds nest the dylib in a subfolder — flatten it.
        let target = dir.appendingPathComponent(expectedName)
        let dirCopy = dir
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if fm.fileExists(atPath: target.path) { return }
            // Use nextObject() rather than for-in: DirectoryEnumerator.makeIterator
            // is unavailable from an async context (a hard error in Swift 6).
            if let enumerator = fm.enumerator(at: dirCopy, includingPropertiesForKeys: nil) {
                while let obj = enumerator.nextObject() {
                    guard let url = obj as? URL, url.lastPathComponent == expectedName else { continue }
                    try? fm.moveItem(at: url, to: target)
                    break
                }
            }
        }.value
    }
}

// MARK: - Shared download plumbing (mirrors EmulatorManager / EngineManager)

private enum DownloadEvent {
    case progress(Double)
    case finished
    case failed(String)
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let continuation: AsyncStream<DownloadEvent>.Continuation

    init(destination: URL, continuation: AsyncStream<DownloadEvent>.Continuation) {
        self.destination = destination
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            continuation.yield(.progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // A 404/5xx body (an HTML error page) must not be installed as the file.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            continuation.yield(.failed(String(localized: "Download refused (HTTP \(http.statusCode)).")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation.yield(.finished)
        } catch {
            continuation.yield(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation.yield(.failed(error.localizedDescription)) }
        continuation.finish()
    }
}
