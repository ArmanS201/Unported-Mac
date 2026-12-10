// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// Apple's GPTK Wine is an x86_64 binary: on Apple silicon it only runs under
/// Rosetta 2. Without Rosetta, `Process.run()` fails with the opaque
/// "Bad CPU type in executable" (EBADARCH). Observed 25 Sep 2026 on macOS 27,
/// where Rosetta 2 was absent (only the RosettaLinux runtime was present).
enum Rosetta {
    /// Present only once Rosetta 2 is installed (`softwareupdate --install-rosetta`).
    private static let runtimePath = "/Library/Apple/usr/libexec/oah/libRosettaRuntime"

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: runtimePath)
    }

    static let missingMessage = String(localized: "Rosetta 2 is not installed on this Mac. GPTK's Wine engine is an Intel (x86_64) app and needs it to start. Install it with the “Install Rosetta 2” button, then try again.")

    /// True if `executable` is Intel-only code on Apple silicon, i.e. needs Rosetta 2.
    static func isNeeded(forExecutable executable: String) -> Bool {
        #if arch(arm64)
        return !hasArm64Slice(executable)
        #else
        return false
        #endif
    }

    /// The reason `executable` cannot start on this Mac, or nil if it can.
    /// Only an x86_64-only binary on Apple silicon without Rosetta is refused.
    static func blockingReason(forExecutable executable: String) -> String? {
        guard !isInstalled, isNeeded(forExecutable: executable) else { return nil }
        return missingMessage
    }

    /// True if `error` is the kernel refusing the binary's architecture.
    static func isBadArchitecture(_ error: Error) -> Bool {
        let ns = error as NSError
        let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        return [ns, underlying].contains { $0?.domain == NSPOSIXErrorDomain && $0?.code == Int(EBADARCH) }
    }

    /// Reads the Mach-O header (thin or fat) and reports whether it carries arm64 code.
    /// Unreadable files count as runnable so the normal launch path reports the error.
    private static func hasArm64Slice(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return true }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8 + 20 * 8), header.count >= 8 else { return true }
        func u32(_ offset: Int, bigEndian: Bool) -> UInt32 {
            let v = header[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return bigEndian ? v : v.byteSwapped
        }
        let arm64: UInt32 = 0x0100_000C
        switch u32(0, bigEndian: true) {
        case 0xCFFA_EDFE:  // MH_MAGIC_64, little-endian on disk
            return u32(4, bigEndian: false) == arm64
        case 0xCAFE_BABE:  // FAT_MAGIC, big-endian
            let count = Int(u32(4, bigEndian: true))
            for i in 0..<count where 8 + i * 20 + 4 <= header.count {
                if u32(8 + i * 20, bigEndian: true) == arm64 { return true }
            }
            return false
        default:
            return true
        }
    }
}

/// Installs Rosetta 2 on the user's request. `softwareupdate` needs root, so it runs
/// through `osascript ... with administrator privileges`: macOS shows its own password
/// prompt, and the app never sees the credentials.
@MainActor @Observable
final class RosettaInstaller {
    static let shared = RosettaInstaller()

    enum Phase: Equatable { case idle, installing, failed(String) }

    private(set) var phase: Phase = .idle
    /// Stored (not the file check itself) so views refresh once an install lands.
    private(set) var isInstalled = Rosetta.isInstalled

    func install() async {
        guard phase != .installing else { return }
        phase = .installing
        let (status, output) = await Task.detached { Self.runPrivilegedInstall() }.value
        isInstalled = Rosetta.isInstalled
        if isInstalled {
            phase = .idle
        } else if output.contains("-128") {
            phase = .idle   // the user cancelled the password prompt
        } else {
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            phase = .failed(String(localized: "Rosetta 2 installation failed (code \(status)). \(detail)"))
        }
    }

    private nonisolated static func runPrivilegedInstall() -> (Int32, String) {
        let script = "do shell script \"/usr/sbin/softwareupdate --install-rosetta --agree-to-license\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
