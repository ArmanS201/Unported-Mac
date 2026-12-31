// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Brings a Windows installer's windows in front of Unported.
///
/// An installer is another macOS app (a Wine process). macOS lets an app come forward
/// only when the active one hands over, so the setup assistant could open right behind
/// Unported's own sheet, invisible, while the sheet waits for it. Unported hands over
/// here, once per window: the user stays free to come back to Unported afterwards.
@MainActor
enum InstallerFocus {
    /// Watches for the installer's windows until the returned task is cancelled. Call it
    /// right before starting the installer: Wine processes already running (Steam, a
    /// game) are left alone.
    static func watch() -> Task<Void, Never> {
        let others = Set(wineApps().map(\.processIdentifier))
        return Task { @MainActor in
            var seen: Set<UInt32> = []
            while !Task.isCancelled {
                raiseNewWindow(ignoring: others, seen: &seen)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func raiseNewWindow(ignoring others: Set<pid_t>, seen: inout Set<UInt32>) {
        let apps = wineApps().filter { !others.contains($0.processIdentifier) }
        guard !apps.isEmpty else { return }
        let windows = SteamManager.windowList(onScreenOnly: true)
        let new = InstallerWindow.new(in: windows, installerPIDs: Set(apps.map(\.processIdentifier)), seen: seen)
        for window in new {
            guard InstallerWindow.isBehindUs(window, in: windows, ourPID: getpid()) else {
                seen.insert(window.id)      // visible: from now on the order is the user's choice
                continue
            }
            guard let app = apps.first(where: { $0.processIdentifier == window.ownerPID }) else { continue }
            // Tried again at the next round until the window is really in front. When the
            // user is in another app, nothing is done until they come back.
            if NSApp.isActive {
                app.activate(from: .current, options: [.activateAllWindows])
            } else if app.isActive {
                app.activate(options: [.activateAllWindows])
            }
            return
        }
    }

    private static func wineApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            !app.isTerminated && app.activationPolicy != .prohibited
                && InstallerWindow.isWine(executableName: app.executableURL?.lastPathComponent,
                                          windowsName: SteamManager.windowsImageName(pid: app.processIdentifier))
        }
    }
}
