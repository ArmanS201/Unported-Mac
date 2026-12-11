// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Sparkle

/// Updates of the app itself, by Sparkle (https://github.com/sparkle-project/Sparkle).
///
/// Sparkle reads the appcast (`SUFeedURL` in Info.plist: appcast.xml at the root of
/// the repository), checks once a day in the background (`SUEnableAutomaticChecks`),
/// and when a newer build is published shows its own window: release notes, then
/// download, install and relaunch. An update is installed only if its EdDSA
/// signature matches `SUPublicEDKey` and the new app is signed by the same team.
/// `package.sh` signs each .dmg and writes the appcast entry.
@MainActor @Observable
final class AppUpdater {
    static let shared = AppUpdater()

    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    @ObservationIgnored private var observation: NSKeyValueObservation?

    /// False while a check or an update is already under way.
    private(set) var canCheckForUpdates = false

    private var updater: SPUUpdater { controller.updater }

    private init() {
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
    }

    /// Daily background check, on by default. The user can turn it off in Updates.
    var automaticallyChecksForUpdates: Bool {
        get { access(keyPath: \.automaticallyChecksForUpdates); return updater.automaticallyChecksForUpdates }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    /// Checks now and always answers, even "you're up to date".
    func checkForUpdates() { controller.checkForUpdates(nil) }
}
