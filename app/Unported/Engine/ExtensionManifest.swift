// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What a `.unportedext` bundle declares in its Info.plist. Pure so it can be unit tested.
///
/// Contract of API version 1: the bundle's executable is a dynamic library exporting the
/// C symbol `UnportedExtensionMakeViewController`, taking no argument and returning a +1
/// retained `NSViewController`. It is called once, on the main thread, the first time the
/// page opens. Unported and the extension share no Swift types, so either can be rebuilt
/// alone. Bump `supportedAPIVersion` only when this contract changes.
struct ExtensionManifest: Equatable {
    static let supportedAPIVersion = 1
    static let fileExtension = "unportedext"
    static let entryPoint = "UnportedExtensionMakeViewController"

    let identifier: String
    let title: String
    let subtitle: String
    let symbol: String
    let version: String
    let executable: String

    enum Problem: Error, Equatable {
        case invalidIdentifier
        case missingField(String)
        case unsupportedAPI(Int)
    }

    init(info: [String: Any]) throws {
        let api = info["UnportedExtensionAPIVersion"] as? Int ?? 0
        guard api == Self.supportedAPIVersion else { throw Problem.unsupportedAPI(api) }

        // The identifier names the install folder: it must not be able to escape it.
        guard let identifier = info["CFBundleIdentifier"] as? String, Self.isSafeIdentifier(identifier)
        else { throw Problem.invalidIdentifier }

        func required(_ key: String) throws -> String {
            guard let value = info[key] as? String, !value.isEmpty else { throw Problem.missingField(key) }
            return value
        }
        self.identifier = identifier
        title = try required("UnportedExtensionTitle")
        executable = try required("CFBundleExecutable")
        guard !executable.contains("/"), !executable.hasPrefix(".") else {
            throw Problem.missingField("CFBundleExecutable")
        }
        subtitle = info["UnportedExtensionSubtitle"] as? String ?? ""
        symbol = info["UnportedExtensionSymbol"] as? String ?? "puzzlepiece.extension"
        version = info["CFBundleShortVersionString"] as? String ?? ""
    }

    static func isSafeIdentifier(_ value: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        return !value.isEmpty && value.count <= 128
            && !value.hasPrefix(".") && !value.contains("..")
            && value.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// Reads the manifest of an extension bundle on disk.
    static func read(from bundle: URL) throws -> ExtensionManifest {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw Problem.missingField("Info.plist") }
        return try ExtensionManifest(info: info)
    }
}
