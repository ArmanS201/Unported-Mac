// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Pure, dependency-free helpers (no actor isolation, no I/O) so they can be unit
// tested by a standalone harness — see app/tests/. The managers delegate to these.

/// Semantic-version comparison with pre-release ordering: a version carrying a
/// `-pre` tag (e.g. "3.0.0-beta.2") ranks *below* the same numeric core without
/// one ("3.0.0"), matching SemVer §11.
enum SemVer {
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        /// Split "3.0.0-beta.2" into the numeric core [3,0,0] and the suffix "beta.2".
        func split(_ s: String) -> (core: [Int], pre: String) {
            let dash = s.firstIndex(of: "-")
            let core = String(dash.map { s[..<$0] } ?? s.suffix(s.count))
            let pre = dash.map { String(s[s.index(after: $0)...]) } ?? ""
            return (core.split(separator: ".").map { Int($0) ?? 0 }, pre)
        }
        let (ca, pa) = split(a), (cb, pb) = split(b)

        // 1) Compare the numeric release cores.
        for i in 0..<max(ca.count, cb.count) {
            let x = i < ca.count ? ca[i] : 0
            let y = i < cb.count ? cb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        // 2) Equal cores: a version *with* a pre-release tag is lower than one without.
        switch (pa.isEmpty, pb.isEmpty) {
        case (true, true):   return .orderedSame
        case (true, false):  return .orderedDescending   // a is final, b is pre-release
        case (false, true):  return .orderedAscending     // a is pre-release, b is final
        case (false, false):
            if pa == pb { return .orderedSame }
            return pa < pb ? .orderedAscending : .orderedDescending
        }
    }
}

/// Ordering for Gcenx's Game Porting Toolkit release tags, which do **not** follow
/// pure SemVer. Within one numeric core (e.g. "3.0") the suffixes rank:
///
///     3.0-beta1 < … < 3.0-beta5 < 3.0 (final) < 3.0-1 < 3.0-2 < 3.0-3
///
/// i.e. "-N" suffixes are *post-release* stable respins (above the bare final), while
/// "-betaN" are *pre-releases* (below it). Pure `SemVer.compare` gets this backwards
/// because it treats every "-x" as a pre-release and orders "3" (numeric) below
/// "beta5". Used to pick the newest engine across the stable + beta channels (and it's
/// also correct for stable-vs-stable, unlike SemVer for builds ≥ "-10").
enum EngineVersion {
    /// (core, class, n) where class orders suffix kinds: 0 = `-betaN` (pre-release),
    /// 1 = bare final, 2 = `-N` (stable respin); `n` orders within a class.
    private static func parse(_ s: String) -> (core: [Int], cls: Int, n: Int) {
        let dash = s.firstIndex(of: "-")
        let coreStr = String(dash.map { s[..<$0] } ?? s.suffix(s.count))
        let core = coreStr.split(separator: ".").map { Int($0) ?? 0 }
        guard let dash else { return (core, 1, 0) }              // bare final, e.g. "3.0"
        let suffix = String(s[s.index(after: dash)...]).lowercased()
        if suffix.hasPrefix("beta") { return (core, 0, Int(suffix.dropFirst(4)) ?? 0) }
        if let n = Int(suffix) { return (core, 2, n) }           // stable respin "-3"
        return (core, 0, 0)                                      // unknown suffix → pre-release
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = parse(a), pb = parse(b)
        for i in 0..<max(pa.core.count, pb.core.count) {
            let x = i < pa.core.count ? pa.core[i] : 0
            let y = i < pb.core.count ? pb.core[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        if pa.cls != pb.cls { return pa.cls < pb.cls ? .orderedAscending : .orderedDescending }
        if pa.n != pb.n { return pa.n < pb.n ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }
}

/// Retry policy for transient network failures: exponential backoff plus a
/// classifier for which URL errors are worth retrying (a timeout is; a 404 or a
/// bad URL isn't). Pure so the timing/classification can be unit tested.
enum RetryPolicy {
    /// Default attempt budget (1 initial try + this many retries).
    static let maxRetries = 3
    static let baseDelay: TimeInterval = 0.5
    static let maxDelay: TimeInterval = 8.0

    /// Backoff before retry `attempt` (0-based): 0.5s, 1s, 2s, 4s… capped.
    static func backoffDelay(attempt: Int) -> TimeInterval {
        guard attempt >= 0 else { return baseDelay }
        let delay = baseDelay * pow(2.0, Double(attempt))
        return min(delay, maxDelay)
    }

    /// True for transient connectivity failures worth retrying. Anything else
    /// (the resource is gone, the URL is bad) should fail fast.
    static func isRetryable(urlErrorCode code: URLError.Code) -> Bool {
        switch code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed, .cannotFindHost,
             .resourceUnavailable:
            return true
        default:
            return false
        }
    }
}

/// Validation of untrusted fields we splice into download URLs, process arguments
/// or filesystem paths (Steam `.acf`/`.vdf` and the persisted library are all
/// editable on disk, so we re-check their fields before acting on them).
enum DownloadValidation {
    /// Dolphin revisions look like "2603a" / "2602-12-abc1234" — alphanumerics and
    /// hyphens only. Rejecting anything else stops a tampered update API response
    /// from injecting path traversal or a different host into the download URL.
    static func isValidDolphinRev(_ rev: String) -> Bool {
        !rev.isEmpty && rev.count <= 64 &&
        rev.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// Steam app IDs are decimal integers. Validating one before we pass it to
    /// `steam.exe -applaunch <id>` or derive a path/UUID from it keeps a tampered
    /// `appmanifest_*.acf` from smuggling anything unexpected through.
    static func isValidSteamAppID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 12 && id.allSatisfy(\.isNumber)
    }

    /// A Wine-prefix folder name must be a single, safe path component: non-empty,
    /// no path separators and no parent-directory traversal. Enforced before any
    /// prefix operation (createDirectory, symlink scrub, `wineserver -k`) so a
    /// tampered library.json can't point them outside the Prefixes/ folder.
    static func isSafePrefixName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.contains("..")
    }
}


/// One engine published as a GitHub release of this project: the
/// `game-porting-toolkit-<version>.tar.xz` archive built by engine-packager, and its
/// `.sha256` file, which the app always checks before installing.
struct EngineRelease: Equatable, Identifiable, Sendable {
    let version: String
    let archiveURL: URL
    let checksumURL: URL
    var id: String { version }
}

/// Reading the project's GitHub releases to find the newest published engine.
/// Pure (JSON in, value out) so it can be unit tested without the network.
enum EngineReleases {
    /// Releases of the project, newest first (GitHub API).
    static let apiURL = URL(string: "https://api.github.com/repos/ArmanS201/Unported-Mac/releases?per_page=100")!
    /// Only files of this project's releases are downloaded, whatever the API returns.
    static let downloadPrefix = "https://github.com/ArmanS201/Unported-Mac/releases/download/"
    static let archivePrefix = "game-porting-toolkit-"
    static let archiveSuffix = ".tar.xz"

    /// The version in an engine archive name (`game-porting-toolkit-4.0-beta3.tar.xz`
    /// → `4.0-beta3`), or nil if the name isn't one or the version has unexpected
    /// characters (it ends up in a folder name).
    static func version(fromArchiveName name: String) -> String? {
        guard name.hasPrefix(archivePrefix), name.hasSuffix(archiveSuffix) else { return nil }
        let v = String(name.dropFirst(archivePrefix.count).dropLast(archiveSuffix.count))
        guard !v.isEmpty, v.count <= 32, v.first?.isNumber == true,
              v.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return v
    }

    /// The newest engine across all published releases (drafts skipped). An archive
    /// counts only with its `.sha256` next to it in the same release, and only when
    /// both are files of this project's releases.
    static func newest(inReleasesJSON data: Data) -> EngineRelease? {
        guard let releases = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var found: [EngineRelease] = []
        for release in releases where (release["draft"] as? Bool) != true {
            var urls: [String: URL] = [:]
            for asset in release["assets"] as? [[String: Any]] ?? [] {
                guard let name = asset["name"] as? String,
                      let link = asset["browser_download_url"] as? String,
                      link.hasPrefix(downloadPrefix), !link.contains(".."),
                      let url = URL(string: link) else { continue }
                urls[name] = url
            }
            for (name, url) in urls {
                guard let v = version(fromArchiveName: name),
                      let sum = urls[name + ".sha256"] else { continue }
                found.append(EngineRelease(version: v, archiveURL: url, checksumURL: sum))
            }
        }
        return found.max { EngineVersion.compare($0.version, $1.version) == .orderedAscending }
    }

    /// The release to offer as an update: newer than the installed engine.
    /// Nothing is offered over an engine of unknown version.
    static func update(latest: EngineRelease?, installed: String?) -> EngineRelease? {
        guard let latest, let installed else { return nil }
        return EngineVersion.compare(latest.version, installed) == .orderedDescending ? latest : nil
    }

    /// The hash in a `.sha256` file (`<64 hex>  <file name>`), lowercased, or nil.
    static func checksum(fromSidecar text: String) -> String? {
        guard let first = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).first
        else { return nil }
        let hex = first.lowercased()
        return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    }
}
