// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The Steam page's main button for one client (native macOS Steam or the Windows
/// client under Wine). A running client is shown, never launched a second time.
///
/// Foundation-only on purpose so `tests/run.sh` can exercise it.
enum SteamClientAction: Equatable {
    case launch
    case show

    init(isRunning: Bool) { self = isRunning ? .show : .launch }

    /// "Launch Steam" / "Show Steam", with " (Windows)" for the Wine client.
    func title(windowsClient: Bool) -> String {
        switch (self, windowsClient) {
        case (.launch, false): String(localized: "Launch Steam")
        case (.show, false):   String(localized: "Show Steam")
        case (.launch, true):  String(localized: "Launch Steam (Windows)")
        case (.show, true):    String(localized: "Show Steam (Windows)")
        }
    }

    var systemImage: String { self == .launch ? "play.fill" : "macwindow" }
}

/// Which Wine process to activate to bring the Windows Steam client forward. Under
/// Wine every Windows process is its own macOS process; Steam's window may belong to
/// `steam.exe` or to its CEF host `steamwebhelper.exe`, so the owner of the largest
/// normal window wins.
enum SteamClientWindow {
    /// Executables of the Steam client itself. `SteamService.exe` and the games
    /// Steam starts are excluded: showing Steam must not raise a game.
    static let clientExecutables: Set<String> = ["steam.exe", "steamwebhelper.exe"]

    static func isClientExecutable(_ name: String) -> Bool {
        clientExecutables.contains(name.lowercased())
    }

    /// Whether a running macOS app is the Steam client. Run from `WineHost`, a Wine
    /// process is named "Unported" for macOS and its executable is the loader (`wine`):
    /// only its Windows command line (`windowsImageName`) tells `steam.exe` apart.
    /// Without the host (fallback), the loader names the process after its `.exe`,
    /// through the display name or the `winetemp` hard link. All three are checked.
    static func isClient(localizedName: String?, executableName: String?,
                         windowsName: String? = nil) -> Bool {
        [localizedName, executableName, windowsName].contains { $0.map(isClientExecutable) ?? false }
    }

    /// The `.exe` name of a Wine process from its `KERN_PROCARGS2` buffer: an `Int32`
    /// argc, the exec path, NUL padding, then argv, whose argv[0] Wine rewrites to the
    /// Windows path (`C:\Program Files (x86)\Steam\steam.exe`, as `ps` shows it).
    /// Nil when the buffer is truncated or argv[0] is empty.
    static func windowsImageName(procArgs: [UInt8]) -> String? {
        guard procArgs.count > 4 else { return nil }
        var i = 4
        while i < procArgs.count, procArgs[i] != 0 { i += 1 }      // exec path
        while i < procArgs.count, procArgs[i] == 0 { i += 1 }      // padding
        guard i < procArgs.count else { return nil }
        var end = i
        while end < procArgs.count, procArgs[end] != 0 { end += 1 }
        guard let argv0 = String(bytes: procArgs[i..<end], encoding: .utf8), !argv0.isEmpty else { return nil }
        let name = argv0.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? argv0
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// One entry of the window server's list (`CGWindowListCopyWindowInfo`).
    struct Window: Equatable {
        let ownerPID: Int32
        let layer: Int
        let width: Double
        let height: Double
        let isOnScreen: Bool
        /// The window server's number, unique per window.
        var id: UInt32 = 0
    }

    /// Smaller windows are tooltips, menus or hidden helper windows, not Steam's UI.
    static let minimumSide = 100.0

    /// The process owning the client's main window: normal layer (0), at least
    /// `minimumSide` on each side, owned by one of `clientPIDs`; on-screen windows
    /// first (a minimized one only as a fallback), then the largest. nil when the
    /// client has no window yet.
    static func ownerToActivate(windows: [Window], clientPIDs: Set<Int32>) -> Int32? {
        windows
            .filter { clientPIDs.contains($0.ownerPID) && $0.layer == 0
                      && $0.width >= minimumSide && $0.height >= minimumSide }
            .max { a, b in
                if a.isOnScreen != b.isOnScreen { return !a.isOnScreen }
                return a.width * a.height < b.width * b.height
            }?
            .ownerPID
    }
}

/// Which windows of a Windows installer to bring forward (see `InstallerFocus`).
enum InstallerWindow {
    /// Whether a running macOS app is a Wine process: the loader itself (`WineHost`),
    /// or, without the host, a process named after its `.exe`.
    static func isWine(executableName: String?, windowsName: String?) -> Bool {
        executableName == "wine" || windowsName?.lowercased().hasSuffix(".exe") == true
    }

    /// The installer's windows not handled yet: visible, normal layer, and large enough to
    /// be a real dialog.
    static func new(in windows: [SteamClientWindow.Window], installerPIDs: Set<Int32>,
                    seen: Set<UInt32>) -> [SteamClientWindow.Window] {
        windows.filter { installerPIDs.contains($0.ownerPID) && !seen.contains($0.id) && isDialog($0) }
    }

    /// Whether one of our own windows is in front of `window`. `windows` is ordered front
    /// to back. The order is what the user sees: macOS can report the installer as the
    /// active app while its window is still behind ours.
    static func isBehindUs(_ window: SteamClientWindow.Window, in windows: [SteamClientWindow.Window],
                           ourPID: Int32) -> Bool {
        windows.prefix { $0.id != window.id }.contains { $0.ownerPID == ourPID && isDialog($0) }
    }

    private static func isDialog(_ w: SteamClientWindow.Window) -> Bool {
        w.isOnScreen && w.layer == 0
            && w.width >= SteamClientWindow.minimumSide && w.height >= SteamClientWindow.minimumSide
    }
}
