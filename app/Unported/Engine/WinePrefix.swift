// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Lets a prefix settle right after its creation.
///
/// Wine's loader already runs `wineboot --init` by itself for the first process of a
/// session. Creating a prefix with an explicit `wineboot --init` therefore starts the
/// service manager (`services.exe`) twice. A program launched at once joins that same
/// session: `RpcSs` then fails to start (`Service database locked`, `err:ole:start_rpcss`)
/// and anything relying on COM, such as an Inno Setup installer, hangs with its window
/// hidden. Once every process of the prefix is gone, the next launch gets a clean
/// session with a single service manager. Reproduced 2 times out of 2 without the wait,
/// 0 out of 2 with it, on engine 4.0-beta4 (2026-12-31).
enum WinePrefix {
    /// `wineserver -w`: returns when the prefix's Wine session is over (measured: 7 to
    /// 8 s after the init). Gives up after `timeout`, so a process that never exits
    /// can't block the launch. Returns whether the session really ended.
    @discardableResult
    nonisolated static func waitUntilIdle(_ prefix: URL, winePath: String,
                                          timeout: TimeInterval = 30) async -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: winePath).deletingLastPathComponent()
            .appendingPathComponent("wineserver")
        p.arguments = ["-w"]
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }

        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning {
            guard Date() < deadline, !Task.isCancelled else {
                p.terminate()   // only the waiting helper, not the prefix's server
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return p.terminationStatus == 0
    }
}
