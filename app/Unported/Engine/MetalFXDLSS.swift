// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// DLSS in DirectX 11/12 games, translated by Apple's D3DMetal to MetalFX.
///
/// The engine already ships Apple's `nvngx.dll` (MetalFX backend) and `nvapi64.dll`, but
/// D3DMetal only exposes them with `D3DM_ENABLE_METALFX=1`, which Unported never set: games
/// never found NGX and kept DLSS greyed out. Measured on Cities: Skylines II, 2026-10-15,
/// one variable at a time: no variable → no `nvngx.dll` loaded; `D3DM_ENABLE_METALFX=1`
/// alone → `nvngx.dll` (the engine's MetalFX one) loaded; NVIDIA identity alone → none.
/// D3DMetal manages the `NGXCore` registry key itself (it wiped a `FullPath` we wrote).
///
/// D3DMetal introduces itself as an AMD Radeon ("AMD Compatibility Mode", 0x1002) and
/// most games only offer DLSS on an NVIDIA RTX card, so the adapter is also renamed to an
/// RTX 4090 (D3DMetal carries DLSS frame generation parameters, an RTX 40 feature; not
/// tested in a game). One switch covers both, so turning it off returns exactly to
/// D3DMetal's defaults.
enum MetalFXDLSS {
    /// System page switch (`@AppStorage` on the same key). On by default.
    static let settingKey = "UnportedDLSSMetalFX"
    /// D3DMetal only translates DLSS to MetalFX on macOS 26 and later (Apple's Read Me for
    /// GPTK 4.0 beta 3, `D3DM_ENABLE_METALFX`). Earlier, the switch stays off: the NVIDIA
    /// identity alone would make games offer a DLSS that cannot work.
    static var isSupported: Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)) }
    static var isEnabled: Bool {
        isSupported && (UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true)
    }

    /// Read by D3DMetal. IDs must keep the `0x`: without it D3DMetal parses them as decimal.
    static let variables: [(name: String, value: String)] = [
        ("D3DM_ENABLE_METALFX", "1"),
        ("D3DM_VENDOR_ID", "0x10DE"),
        ("D3DM_DEVICE_ID", "0x2684"),
        ("D3DM_DEVICE_DESCRIPTION", "NVIDIA GeForce RTX 4090"),
    ]

    /// Variables for a launch; none under WineD3D (compatibility mode), where D3DMetal
    /// isn't involved.
    static func environment(enabled: Bool, compatibility: Bool) -> [String: String] {
        guard enabled, !compatibility else { return [:] }
        return Dictionary(uniqueKeysWithValues: variables.map { ($0.name, $0.value) })
    }

    /// `wine reg …` commands mirroring the switch into `HKCU\Environment`, the only way a
    /// variable reaches the games Steam spawns (same reason as the Metal HUD).
    static func registryCommands(enabled: Bool) -> [[String]] {
        variables.map { variable in
            enabled
                ? ["reg", "add", #"HKCU\Environment"#, "/v", variable.name, "/d", variable.value, "/f"]
                : ["reg", "delete", #"HKCU\Environment"#, "/v", variable.name, "/f"]
        }
    }

    /// Prefix marker recording which state was last written.
    static func marker(enabled: Bool) -> String { ".unported_dlss_\(enabled ? 1 : 0)" }

    /// `<engine>/wine/lib/wine` for a given `wine64` path.
    static func wineLib(forWineAt winePath: String) -> URL {
        URL(fileURLWithPath: winePath)          // …/wine/bin/wine64
            .deletingLastPathComponent()        // …/wine/bin
            .deletingLastPathComponent()        // …/wine
            .appendingPathComponent("lib/wine")
    }

    /// Wine 11 looks up the builtin of `nvapi64.dll` under the name `nvapi.dll` (trace:
    /// `find_builtin_dll looking for "nvapi.dll" for file …\nvapi64.dll`), but Apple's
    /// redist only has `nvapi64.dll`. Wine then loads the bare system32 copy, without its
    /// Unix side, its initialisation fails, and D3DMetal (which loads nvapi64 before
    /// publishing NGX) deletes `NGXCore\FullPath`: games find no NGX and grey DLSS out.
    /// Verified 2026-10-15: with `nvapi.dll` + `nvapi.so` present, nvapi64 initialises and
    /// D3DMetal writes `FullPath = C:\windows\system32`. Repairs engines already installed;
    /// engine-packager adds both files to new ones. True when the builtin is in place.
    static func ensureNVAPIBuiltin(wineLib: URL) -> Bool {
        let fm = FileManager.default
        let win = wineLib.appendingPathComponent("x86_64-windows")
        let unix = wineLib.appendingPathComponent("x86_64-unix")
        let apple = win.appendingPathComponent("nvapi64.dll")
        guard fm.fileExists(atPath: apple.path) else { return false }
        let dll = win.appendingPathComponent("nvapi.dll")
        if !fm.fileExists(atPath: dll.path) {
            guard (try? fm.copyItem(at: apple, to: dll)) != nil else { return false }
        }
        let so = unix.appendingPathComponent("nvapi.so")
        if (try? fm.attributesOfItem(atPath: so.path)) == nil {
            let appleSo = unix.appendingPathComponent("nvapi64.so")
            if let target = try? fm.destinationOfSymbolicLink(atPath: appleSo.path) {
                guard (try? fm.createSymbolicLink(atPath: so.path, withDestinationPath: target)) != nil else { return false }
            } else {
                guard (try? fm.copyItem(at: appleSo, to: so)) != nil else { return false }
            }
        }
        return true
    }
}
