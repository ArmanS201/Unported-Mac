// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Readers for the Windows Steam client's own log files, the only reliable view Unported
/// has on what Steam is doing: the client is a separate Wine process tree that
/// outlives the `steam.exe` we spawn, and `steam.exe -applaunch` is a thin helper that
/// exits as soon as it has handed the request over.
///
/// Foundation-only on purpose so `tests/run.sh` can exercise the parsers.
enum SteamConnectionLog {
    /// Marker line Steam writes once a login is fully processed (`-applaunch` works
    /// from that point on).
    static let loggedOnMarker = "RecvMsgClientLogOnResponse() : processing complete"

    /// Connection state carried by a log line: `[date] [Logged On, 4, 403] …` → "Logged On".
    /// Lines without a state (`IPv6 UDP connectivity test …`) give nil.
    static func state(ofLine line: String) -> String? {
        // Skip the timestamp `[2025-01-02 10:00:32] `.
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        var rest = line[line.index(after: close)...]
        while rest.first == " " { rest = rest.dropFirst() }
        guard rest.hasPrefix("["), let comma = rest.firstIndex(of: ",") else { return nil }
        let state = rest[rest.index(after: rest.startIndex)..<comma]
        // States are words ("Logged On", "Connecting"); a `[U:1:…]` steam id is not one.
        guard !state.isEmpty, state.allSatisfy({ $0.isLetter || $0 == " " }) else { return nil }
        return String(state)
    }

    /// The last connection state found in `text`, or nil when no line carries one.
    static func lastState(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            if let s = state(ofLine: String(line)) { return s }
        }
        return nil
    }

    /// True when the last state in `text` says the client is logged in. A session that
    /// ended normally leaves `[Logging Off, …] Log session ended` behind, so a stale
    /// "Logged On" from a previous run never counts.
    static func isLoggedOn(_ text: String) -> Bool { lastState(in: text) == "Logged On" }

    /// True when the text *appended* since a launch contains a fresh login. Unlike
    /// `isLoggedOn`, a later logout in the same chunk still counts as "it logged in":
    /// callers use this while waiting for a client that was just started.
    static func containsFreshLogin(_ text: String) -> Bool {
        text.contains(loggedOnMarker)
    }

    /// Reads the tail of the connection log and tells whether the client is logged in.
    /// A missing or empty log means "not logged in".
    static func isLoggedOn(logAt url: URL, tailBytes: Int = 64 * 1024) -> Bool {
        guard let text = tail(of: url, bytes: tailBytes) else { return false }
        return isLoggedOn(text)
    }

    /// Last `bytes` of a file as UTF-8 text (lossy at the cut), nil if unreadable.
    static func tail(of url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// `logs/gameprocess_log.txt`: Steam notes every game process it starts and stops.
/// After `-applaunch`, this is how Unported follows the game's real lifetime.
///
///     [2026-10-18 14:22:32] AppID 440 adding PID 1344 as a tracked process ""C:\…\tf_win64.exe" -steam"
///     [2026-10-18 15:02:23] AppID 440 no longer tracking PID 1344, exit code 0
///     [2026-10-18 15:02:23] Remove 440 from running list
enum SteamGameProcessLog {
    enum Event: Equatable {
        /// Steam started a process for the game; `executable` is its file name
        /// (`tf_win64.exe`), what a `pkill -f` needs to close it.
        case started(executable: String)
        /// Steam no longer counts the game as running.
        case stopped
    }

    /// Events for `appID`, in log order, found in `text`.
    static func events(for appID: String, in text: String) -> [Event] {
        let adding = "AppID \(appID) adding PID "
        let remove = "Remove \(appID) from running list"
        var out: [Event] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if let range = line.range(of: adding) {
                let rest = line[range.upperBound...]
                guard let cmd = rest.range(of: " as a tracked process ") else { continue }
                out.append(.started(executable: executableName(fromCommandLine: String(rest[cmd.upperBound...]))))
            } else if line.hasSuffix(remove) {
                out.append(.stopped)
            }
        }
        return out
    }

    /// File name of the program in a Steam-logged command line. Steam wraps the whole
    /// line in quotes and quotes the path again when it has spaces:
    /// `""C:\a b\game.exe" -steam"` and `"game.exe -x"` both give `game.exe`.
    static func executableName(fromCommandLine raw: String) -> String {
        var s = raw
        while s.hasPrefix("\"") { s.removeFirst() }
        // Up to the closing quote when the path was quoted, else the whole line.
        if let q = s.firstIndex(of: "\"") { s = String(s[..<q]) }
        // An unquoted `C:\\Games\\game.exe -steam` still carries arguments: cut after the
        // first `.exe` that ends a word.
        var search = s.startIndex
        while let r = s.range(of: ".exe", options: .caseInsensitive, range: search..<s.endIndex) {
            if r.upperBound == s.endIndex || s[r.upperBound] == " " {
                s = String(s[..<r.upperBound])
                break
            }
            search = r.upperBound
        }
        let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return trimmed.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? trimmed
    }
}

/// Drive letters in a prefix's `dosdevices`. Wine's mountmgr adds one per mounted
/// volume and never removes them: this Mac's Steam prefix carried `d:` → an Xcode
/// Metal toolchain cryptex, `f:`–`h:` → iOS Simulator volumes, plus `d::`… raw-device
/// links to disks that no longer exist. Steam enumerates every drive at login and in
/// its library views; dead or foreign drives only slow that down (and once hung it:
/// see engine-packager patch 0004). Only `/Volumes/…` is a drive a user expects.
enum PrefixDrives {
    /// Drive letters the app manages itself (`y:` program folder, `x:` ROM folder) or
    /// that Wine needs (`c:` the prefix, `z:` the jail).
    static let reserved: Set<String> = ["c:", "x:", "y:", "z:"]

    /// True for a `dosdevices` entry that should go: a drive letter (`d:`) pointing
    /// outside `/Volumes/` or at nothing, or a raw device link (`d::`) whose device is
    /// gone. `destination` is the symlink target, `exists` whether it resolves.
    static func isStale(name: String, destination: String, exists: Bool) -> Bool {
        let lower = name.lowercased()
        guard lower.count == 2 || lower.count == 3,
              let first = lower.first, first.isLetter, first.isASCII,
              lower.dropFirst().allSatisfy({ $0 == ":" }) else { return false }
        if reserved.contains(lower) { return false }
        if lower.count == 3 { return !exists }             // `d::` → /dev/rdiskN
        if !exists { return true }
        return !(destination.hasPrefix("/Volumes/") && destination.count > "/Volumes/".count)
    }
}

/// What the end of the `steam.exe` Unported spawned means.
///
/// Steam updates itself at its first start, exits with code 42 and starts again as a new
/// process, about a second or more later (its files are being replaced). Looking only
/// once reported this as a failure: "The process stopped (code 42)".
enum SteamClientExit {
    static let restartCode: Int32 = 42

    /// Whether a Steam client is alive after that exit. Looks once after `every`, or, for
    /// a restart, until one shows up, `restartGrace` seconds at most.
    static func isBack(exitCode: Int32, every: Duration = .milliseconds(700),
                       restartGrace: TimeInterval = 20,
                       isRunning: @escaping @Sendable () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(exitCode == restartCode ? restartGrace : 0)
        repeat {
            try? await Task.sleep(for: every)
            if await Task.detached(operation: { isRunning() }).value { return true }
        } while Date() < deadline && !Task.isCancelled
        return false
    }
}
