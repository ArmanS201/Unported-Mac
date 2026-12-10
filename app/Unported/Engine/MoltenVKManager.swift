// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import CryptoKit

/// Downloads and caches a native arm64/universal MoltenVK (Vulkan→Metal) for the
/// libretro Vulkan hardware-render path. The engine's bundled MoltenVK is x86_64
/// only (it serves Rosetta Wine), so the native arm64 app fetches its own from
/// Khronos's official MoltenVK release. Verified on first use by loading it and
/// enumerating the Apple GPU.
@MainActor
@Observable
final class MoltenVKManager {
    static let shared = MoltenVKManager()

    enum Phase: Equatable {
        case idle
        case downloading
        case extracting
        case ready
        case failed(String)
    }
    var phase: Phase = .idle

    /// Pinned Khronos MoltenVK release (universal arm64 + x86_64). Bump deliberately.
    static let version = "1.4.1"
    static let releaseURL = URL(string: "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.1/MoltenVK-macos.tar")!

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Unported", isDirectory: true)
    }
    static var installDir: URL { supportDir.appendingPathComponent("MoltenVK", isDirectory: true) }
    static var dylibURL: URL { installDir.appendingPathComponent("libMoltenVK.dylib") }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: dylibURL.path) }

    private struct MVKError: Error { let text: String }

    /// Ensure a usable libMoltenVK.dylib is on disk; returns its URL or nil on failure.
    func ensure() async -> URL? {
        do {
            // Already on disk: verify it hasn't changed since install before we
            // hand the path to dlopen (same trust model as the libretro cores).
            if Self.isInstalled {
                try await verifyOrPin()
                phase = .ready
                return Self.dylibURL
            }
            phase = .downloading
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("MoltenVK-\(UUID().uuidString).tar")
            // Retry transient network failures (timeout, connection lost) with
            // backoff; a bad HTTP status is permanent and fails immediately.
            let (downloaded, response) = try await withRetry {
                try await URLSession.shared.download(from: Self.releaseURL)
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw MVKError(text: String(localized: "Could not download MoltenVK (HTTP \(http.statusCode))."))
            }
            try? FileManager.default.removeItem(at: tmp)
            try FileManager.default.moveItem(at: downloaded, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }

            phase = .extracting
            try await extractDylib(from: tmp)
            guard Self.isInstalled else {
                throw MVKError(text: String(localized: "libMoltenVK.dylib not found after extraction."))
            }
            // Graduated code-signature gate: refuse a *tampered* signature, allow
            // signed/unsigned (TOFU pin below tracks later changes). The dylib is
            // loaded into our own address space, so this runs before we trust it.
            let verdict = await CodeSigning.verifyDylib(at: Self.dylibURL)
            if verdict.shouldRefuse {
                throw MVKError(text: String(localized: "MoltenVK: invalid code signature (the binary may have been tampered with). Installation refused (security)."))
            }
            if verdict != .notarized {
                NSLog("MoltenVKManager: MoltenVK not notarized (\(verdict)), allowed; integrity tracked by SHA-256 digest.")
            }
            // Record/verify the integrity pin BEFORE stripping quarantine: anchor
            // trust on its bytes first, then dequarantine so dlopen will accept it.
            try await verifyOrPin()
            await dequarantine(Self.dylibURL)
            phase = .ready
            return Self.dylibURL
        } catch {
            phase = .failed((error as? MVKError)?.text ?? error.localizedDescription)
            return nil
        }
    }

    // MARK: Integrity (SHA-256, pinned-version + trust-on-first-use)
    //
    // libMoltenVK.dylib is dlopen'd into Unported's process, so a tampered copy runs
    // with the app's privileges. We anchor trust on the binary's hash:
    //   • If `pinnedHash` is set, the dylib MUST match it (strongest).
    //   • Otherwise trust-on-first-use: record the hash on first install, then
    //     refuse to load if the on-disk bytes ever change afterwards.
    // The release URL is version-pinned, so a published hash can be filled in
    // here later to upgrade from TOFU to a hard pin.

    /// Known-good SHA-256 of the extracted libMoltenVK.dylib for the pinned
    /// release (v1.4.1, Khronos universal build). A hard pin protects even the
    /// first download (which TOFU can't). Recompute and update this whenever
    /// `version`/`releaseURL` is bumped:
    ///   curl -sL <releaseURL> | tar -xO … libMoltenVK.dylib | shasum -a 256
    static let pinnedHash: String? = "d3ee87b2d98c0b7d5db7bcd1e51b010fe998f755f26c09a83768275499b7a398"

    private static var pinURL: URL { supportDir.appendingPathComponent("moltenvk_pin.json") }

    private static func loadPins() -> [String: String] {
        guard let data = try? Data(contentsOf: pinURL),
              let pins = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return pins
    }
    private static func savePins(_ pins: [String: String]) {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(pins) {
            try? data.write(to: pinURL, options: .atomic)
        }
    }

    private func sha256OfDylib() async -> String? {
        let path = Self.dylibURL.path
        return await Task.detached(priority: .userInitiated) { () -> String? in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Enforce the pinned hash, or record/verify the trust-on-first-use pin. The
    /// pin is keyed by version so a deliberate version bump re-pins cleanly.
    private func verifyOrPin() async throws {
        guard let hash = await sha256OfDylib() else {
            throw MVKError(text: String(localized: "Could not verify the integrity of MoltenVK."))
        }
        if let pinned = Self.pinnedHash {
            guard hash == pinned else {
                throw MVKError(text: String(localized: "MoltenVK: digest does not match the known pin. Loading refused (security)."))
            }
            return
        }
        var pins = Self.loadPins()
        let key = Self.version
        if let known = pins[key] {
            guard hash == known else {
                throw MVKError(text: String(localized: "MoltenVK: the binary has changed since it was installed (security). Delete the MoltenVK folder to reinstall it cleanly."))
            }
        } else {
            pins[key] = hash          // trust on first use
            Self.savePins(pins)
        }
    }

    /// Extract the dylib out of MoltenVK-macos.tar. The archive nests it under a
    /// versioned path, so we extract to a scratch dir and locate it by name.
    private func extractDylib(from archive: URL) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mvk-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archivePath = archive.path, scratchPath = scratch.path
        let status = try await Task.detached(priority: .userInitiated) { () -> Int32 in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = ["-xf", archivePath, "-C", scratchPath]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else { throw MVKError(text: String(localized: "Extraction failed (tar code \(status)).")) }

        // Locate libMoltenVK.dylib in the extracted tree and copy it into place.
        guard let found = locateDylib(in: scratch) else {
            throw MVKError(text: String(localized: "libMoltenVK.dylib is missing from the MoltenVK archive."))
        }
        try FileManager.default.createDirectory(at: Self.installDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: Self.dylibURL)
        try FileManager.default.copyItem(at: found, to: Self.dylibURL)
    }

    private func locateDylib(in dir: URL) -> URL? {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in en where url.lastPathComponent == "libMoltenVK.dylib" {
            return url
        }
        return nil
    }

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
}
