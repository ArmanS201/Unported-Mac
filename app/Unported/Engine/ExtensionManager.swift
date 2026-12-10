// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import Observation

struct InstalledExtension: Identifiable, Equatable {
    let manifest: ExtensionManifest
    let url: URL
    var id: String { manifest.identifier }
}

/// A `.unportedext` opened by the user, waiting for confirmation before being installed.
struct PendingExtensionInstall: Identifiable {
    let manifest: ExtensionManifest
    let url: URL
    var id: String { manifest.identifier }
}

/// Installs and loads `.unportedext` bundles from Application Support/Unported/Extensions.
/// Code is only loaded when a page first opens, so a broken extension can never stop
/// Unported from starting. A loaded library cannot be unloaded: replacing one takes effect
/// at the next launch.
@MainActor @Observable
final class ExtensionManager {
    static let shared = ExtensionManager()

    private(set) var installed: [InstalledExtension] = []
    var pendingInstall: PendingExtensionInstall?
    /// Message for the user, shown in an alert.
    var notice: String?

    @ObservationIgnored private var controllers: [String: NSViewController] = [:]

    private static let directory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Unported/Extensions", isDirectory: true)

    private init() { scan() }

    func scan() {
        let bundles = (try? FileManager.default.contentsOfDirectory(
            at: Self.directory, includingPropertiesForKeys: nil)) ?? []
        installed = bundles
            .filter { $0.pathExtension == ExtensionManifest.fileExtension }
            .compactMap { url in
                (try? ExtensionManifest.read(from: url)).map { InstalledExtension(manifest: $0, url: url) }
            }
            .sorted { $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }
    }

    // MARK: Install

    /// First step of an install: reads the bundle and asks the user to confirm.
    func requestInstall(_ url: URL) {
        do {
            pendingInstall = PendingExtensionInstall(manifest: try ExtensionManifest.read(from: url), url: url)
        } catch ExtensionManifest.Problem.unsupportedAPI {
            notice = String(localized: "This extension is not compatible with this version of Unported.")
        } catch {
            notice = String(localized: "This file is not a valid Unported extension.")
        }
    }

    func confirmInstall(_ pending: PendingExtensionInstall) async {
        let source = pending.url
        let verdict = await CodeSigning.verifyDylib(at: source)
        guard verdict == .signedNotNotarized || verdict == .notarized else {
            notice = String(localized: "This extension's signature is missing or invalid.")
            return
        }
        let target = Self.directory.appendingPathComponent(
            "\(pending.manifest.identifier).\(ExtensionManifest.fileExtension)")
        let wasLoaded = controllers[pending.manifest.identifier] != nil
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let staged = Self.directory.appendingPathComponent(".install-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: source, to: staged)
            Self.clearQuarantine(staged)
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: staged)
            } else {
                try FileManager.default.moveItem(at: staged, to: target)
            }
        } catch {
            notice = String(localized: "Could not install: \(error.localizedDescription)")
            return
        }
        scan()
        if wasLoaded { notice = String(localized: "Relaunch Unported to use the new version.") }
    }

    /// The user chose to install this bundle; the signature was checked just before.
    private nonisolated static func clearQuarantine(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-dr", "com.apple.quarantine", url.path]
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    func uninstall(_ item: InstalledExtension) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        } catch {
            notice = String(localized: "Could not remove: \(error.localizedDescription)")
        }
        scan()
    }

    // MARK: Load

    enum LoadError: Error { case library(String), entryPoint, noController }

    /// Loads the extension if needed. The controller lives as long as the app, so its
    /// state (an injection in progress, for instance) survives leaving the page.
    func viewController(for item: InstalledExtension) throws -> NSViewController {
        if let existing = controllers[item.id] { return existing }

        let library = item.url.appendingPathComponent("Contents/MacOS/\(item.manifest.executable)")
        guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
            throw LoadError.library(dlerror().map { String(cString: $0) } ?? "")
        }
        guard let symbol = dlsym(handle, ExtensionManifest.entryPoint) else { throw LoadError.entryPoint }
        typealias Entry = @convention(c) () -> UnsafeMutableRawPointer?
        let make = unsafeBitCast(symbol, to: Entry.self)
        guard let raw = make(),
              let controller = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue() as? NSViewController
        else { throw LoadError.noController }
        controllers[item.id] = controller
        return controller
    }
}
