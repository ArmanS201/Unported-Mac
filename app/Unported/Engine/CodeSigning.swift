// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Best-effort macOS code-signature / notarization check, used as a *graduated*
/// gate before we strip quarantine from a freshly downloaded binary.
///
/// Stripping `com.apple.quarantine` removes Gatekeeper's check; this re-creates
/// the part we can, while staying friendly to legitimate community builds:
///   • a *tampered* signature is a hard failure (we refuse to run it),
///   • a valid-but-not-notarized or unsigned build is allowed — integrity is
///     then anchored by the per-manager SHA-256 trust-on-first-use pin.
enum CodeSignVerdict {
    case notarized            // valid signature + accepted by Gatekeeper (spctl)
    case signedNotNotarized   // valid signature, not notarized
    case unsigned             // no signature at all
    case invalid              // signature present but broken/tampered → refuse

    /// Only a broken signature blocks the install; everything else proceeds.
    var shouldRefuse: Bool { self == .invalid }
}

enum CodeSigning {
    /// Verify a `.app` bundle, including a Gatekeeper (notarization) assessment.
    static func verifyApp(at url: URL) async -> CodeSignVerdict {
        await verify(path: url.path, assessType: "execute")
    }

    /// Verify a standalone dylib. `spctl` execute-assessment isn't meaningful for
    /// a loadable library, so we judge on signature integrity only.
    static func verifyDylib(at url: URL) async -> CodeSignVerdict {
        await verify(path: url.path, assessType: nil)
    }

    private static func verify(path: String, assessType: String?) async -> CodeSignVerdict {
        await Task.detached(priority: .userInitiated) { () -> CodeSignVerdict in
            // 1) Is the signature itself intact? (catches post-signing tampering)
            let (codeStatus, codeErr) = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", path])
            if codeStatus != 0 {
                let e = codeErr.lowercased()
                if e.contains("not signed") || e.contains("no signature") || e.contains("unsigned") {
                    return .unsigned
                }
                return .invalid          // signature present but broken → tampered
            }
            // 2) Gatekeeper / notarization assessment (apps only).
            if let type = assessType {
                let (spStatus, _) = run("/usr/sbin/spctl", ["--assess", "--type", type, path])
                return spStatus == 0 ? .notarized : .signedNotNotarized
            }
            return .signedNotNotarized
        }.value
    }

    /// Run a tool, returning (exit status, stderr). stderr is small for codesign/
    /// spctl, so reading-then-waiting can't deadlock here.
    private static func run(_ tool: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
