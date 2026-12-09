// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Fullscreen that works on any Mac and any screen.
///
/// Under Wine on macOS, a game going exclusive fullscreen makes winemac switch the real
/// monitor to the game's mode. That switch can fail: Team Fortress 2 asks for 640x480
/// (its fallback when its saved resolution isn't a mode of the current screen), the
/// first switch goes through, the second one fails, and wined3d's CreateDevice returns
/// D3DERR_NOTAVAILABLE ("Failed to create D3D device!"). Verified by `+display` trace,
/// 2026-10-15. Two layers fix it:
///
/// 1. **`EmulateModeset`** (every prefix, every game): Wine 11's win32u then only
///    pretends to change modes, the monitor is never touched. The option sits under the
///    historical `X11 Driver` key but win32u reads it for every driver, winemac included.
///    Verified: TF2 starts 2/2 in the config that failed, no `ChangeDisplaySettings`.
/// 2. **Source engine games** also get a borderless window at the main screen's size,
///    which Wine reports in points ("looks like" resolution). Otherwise a saved
///    resolution from another screen sends them back to 640x480, now merely emulated
///    (stretched). Verified on TF2: `-windowed -noborder -w 2048 -h 1152`, no mode change.
enum FullscreenFit {
    /// `wine reg add …` arguments that turn mode emulation on in a prefix.
    static let emulateModesetArguments = ["reg", "add", #"HKCU\Software\Wine\X11 Driver"#,
                                          "/v", "EmulateModeset", "/t", "REG_SZ", "/d", "y", "/f"]

    /// Source command line for a borderless window covering a `width` x `height` screen.
    static func sourceArguments(width: Int, height: Int) -> [String] {
        guard width > 0, height > 0 else { return [] }
        return ["-windowed", "-noborder", "-w", String(width), "-h", String(height)]
    }

    /// Source 1 games ship their D3D9 renderer as `shaderapidx9.dll`: in `bin` (32-bit),
    /// `bin/x64` (TF2) or `bin/win64` (Half-Life 2 since the 20th anniversary update).
    static func isSourceEngine(installDir: URL) -> Bool {
        ["bin", "bin/x64", "bin/win64"].contains {
            FileManager.default.fileExists(atPath: installDir.appendingPathComponent($0)
                .appendingPathComponent("shaderapidx9.dll").path)
        }
    }

    /// Extra arguments for `steam.exe -applaunch <appid>`: the screen-size window for
    /// Source games, nothing for the others (they pick the desktop size on their own).
    static func steamGameArguments(installDir: URL?, width: Int, height: Int) -> [String] {
        guard let installDir, isSourceEngine(installDir: installDir) else { return [] }
        return sourceArguments(width: width, height: height)
    }
}
