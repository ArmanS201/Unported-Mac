// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Minimal dependency-free test runner for Unported's pure logic. There's no SwiftPM
// package here (the app is built via build.sh over globbed sources), so this is a
// standalone executable: `tests/run.sh` compiles it with the pure source files.

var failures = 0
func check(_ cond: Bool, _ name: String) {
    if cond { print("  ✓ \(name)") }
    else { print("  ✗ \(name)"); failures += 1 }
}

// MARK: SemVer.compare

print("SemVer.compare")
check(SemVer.compare("1.0.0", "1.0.0") == .orderedSame, "equal versions")
check(SemVer.compare("1.0.1", "1.0.0") == .orderedDescending, "patch greater")
check(SemVer.compare("1.0.0", "1.0.1") == .orderedAscending, "patch lesser")
check(SemVer.compare("2.0.0", "1.9.9") == .orderedDescending, "major dominates")
check(SemVer.compare("1.2.0", "1.10.0") == .orderedAscending, "numeric, not lexical (2 < 10)")
check(SemVer.compare("1.0", "1.0.0") == .orderedSame, "missing components are zero")
check(SemVer.compare("1.0.0-beta.1", "1.0.0") == .orderedAscending, "pre-release < final")
check(SemVer.compare("1.0.0", "1.0.0-beta.1") == .orderedDescending, "final > pre-release")
check(SemVer.compare("1.0.0-beta.1", "1.0.0-beta.2") == .orderedAscending, "pre-release ordered")
check(SemVer.compare("1.0.0-beta.2", "1.0.0-beta.2") == .orderedSame, "same pre-release")
// A higher numeric core beats any pre-release tagging on the lower one.
check(SemVer.compare("1.0.1-beta", "1.0.0") == .orderedDescending, "core wins over pre-tag")
// Apple GPTK engine versions use Gcenx's "<core>-<build>" tag scheme (e.g. "3.0-3").
// The "-3" parses as a pre-release suffix, so these must order by build number, and a
// same-version check must NOT spuriously offer an "update" (the engine update check
// compares the installed version against the latest GitHub release this way).
check(SemVer.compare("3.0-3", "3.0-3") == .orderedSame, "Unported same build → no update")
check(SemVer.compare("3.0-4", "3.0-3") == .orderedDescending, "Unported newer build is greater")
check(SemVer.compare("3.1", "3.0-3") == .orderedDescending, "Unported newer core beats older build")
check(SemVer.compare("3.0-3", "3.1") == .orderedAscending, "Unported older build < newer core")

// MARK: EngineVersion.compare (beta channel ordering; NOT pure SemVer)

print("EngineVersion.compare")
// Within one core: beta < final < stable respin ("-N").
check(EngineVersion.compare("3.0-beta1", "3.0-beta5") == .orderedAscending, "beta ordered by number")
check(EngineVersion.compare("3.0-beta5", "3.0") == .orderedAscending, "beta < final")
check(EngineVersion.compare("3.0", "3.0-1") == .orderedAscending, "final < respin -1")
check(EngineVersion.compare("3.0-3", "3.0-2") == .orderedDescending, "respin -3 > -2")
// The trap SemVer gets backwards: stable "3.0-3" must outrank "3.0-beta5".
check(EngineVersion.compare("3.0-3", "3.0-beta5") == .orderedDescending, "stable respin > beta")
check(EngineVersion.compare("3.0-beta5", "3.0-3") == .orderedAscending, "beta < stable respin")
// Numeric core dominates the suffix class (a future 4.0 beta beats installed 3.0-3).
check(EngineVersion.compare("4.0-beta1", "3.0-3") == .orderedDescending, "newer core beta > old stable")
check(EngineVersion.compare("3.0-3", "4.0-beta1") == .orderedAscending, "old stable < newer core beta")
// Same version → no spurious update offered.
check(EngineVersion.compare("3.0-3", "3.0-3") == .orderedSame, "identical → no update")
// Build numbers compared numerically, not lexically (the "-10 vs -9" SemVer bug).
check(EngineVersion.compare("3.0-10", "3.0-9") == .orderedDescending, "respin -10 > -9 (numeric)")

// MARK: EngineReleases (engine published as a GitHub release)

print("EngineReleases")
check(EngineReleases.version(fromArchiveName: "game-porting-toolkit-4.0-beta3.tar.xz") == "4.0-beta3", "version from archive name")
check(EngineReleases.version(fromArchiveName: "game-porting-toolkit-4.0-beta3.tar.xz.sha256") == nil, "checksum file is not an archive")
check(EngineReleases.version(fromArchiveName: "game-porting-toolkit-../x.tar.xz") == nil, "no path in a version")
check(EngineReleases.version(fromArchiveName: "game-porting-toolkit-.tar.xz") == nil, "empty version")
check(EngineReleases.version(fromArchiveName: "Unported.dmg") == nil, "other files ignored")
do {
    let base = "https://github.com/ArmanS201/Unported-Mac/releases/download/"
    func asset(_ tag: String, _ name: String, host: String? = nil) -> String {
        #"{"name":"\#(name)","browser_download_url":"\#(host ?? base)\#(tag)/\#(name)"}"#
    }
    func release(_ tag: String, draft: Bool = false, _ assets: [String]) -> String {
        #"{"tag_name":"\#(tag)","draft":\#(draft),"assets":[\#(assets.joined(separator: ","))]}"#
    }
    func json(_ releases: [String]) -> Data { Data("[\(releases.joined(separator: ","))]".utf8) }
    let b3 = release("engine-4.0-beta3", [asset("engine-4.0-beta3", "game-porting-toolkit-4.0-beta3.tar.xz"),
                                          asset("engine-4.0-beta3", "game-porting-toolkit-4.0-beta3.tar.xz.sha256")])
    let final = release("engine-4.0", [asset("engine-4.0", "game-porting-toolkit-4.0.tar.xz"),
                                       asset("engine-4.0", "game-porting-toolkit-4.0.tar.xz.sha256")])
    let noSum = release("engine-4.1", [asset("engine-4.1", "game-porting-toolkit-4.1.tar.xz")])
    let draft = release("engine-5.0", draft: true, [asset("engine-5.0", "game-porting-toolkit-5.0.tar.xz"),
                                                   asset("engine-5.0", "game-porting-toolkit-5.0.tar.xz.sha256")])
    let elsewhere = release("engine-6.0", [asset("engine-6.0", "game-porting-toolkit-6.0.tar.xz", host: "https://example.com/"),
                                           asset("engine-6.0", "game-porting-toolkit-6.0.tar.xz.sha256", host: "https://example.com/")])
    let app = release("v1.0.0", [asset("v1.0.0", "Unported-1.0.0.dmg")])
    let newest = EngineReleases.newest(inReleasesJSON: json([app, noSum, draft, elsewhere, b3, final]))
    check(newest?.version == "4.0", "newest engine: final 4.0 beats 4.0-beta3")
    check(newest?.archiveURL.absoluteString == base + "engine-4.0/game-porting-toolkit-4.0.tar.xz", "archive url")
    check(newest?.checksumURL.absoluteString == base + "engine-4.0/game-porting-toolkit-4.0.tar.xz.sha256", "checksum url")
    check(EngineReleases.newest(inReleasesJSON: json([app])) == nil, "no engine in the releases")
    check(EngineReleases.newest(inReleasesJSON: json([noSum, draft, elsewhere])) == nil, "without checksum, draft or other host: nothing")
    check(EngineReleases.newest(inReleasesJSON: Data(#"{"message":"Not Found"}"#.utf8)) == nil, "API error: nothing")
    check(EngineReleases.update(latest: newest, installed: "4.0-beta3")?.version == "4.0", "update offered over an older engine")
    check(EngineReleases.update(latest: newest, installed: "4.0") == nil, "same version: no update")
    check(EngineReleases.update(latest: newest, installed: "4.0-1") == nil, "newer installed: no update")
    check(EngineReleases.update(latest: newest, installed: nil) == nil, "unknown installed version: no update")
}
check(EngineReleases.checksum(fromSidecar: String(repeating: "aB", count: 32) + "  game-porting-toolkit-4.0.tar.xz\n") == String(repeating: "ab", count: 32), "checksum parsed, lowercased")
check(EngineReleases.checksum(fromSidecar: "1234  x.tar.xz") == nil, "short hash rejected")
check(EngineReleases.checksum(fromSidecar: "") == nil, "empty sidecar")

// MARK: DownloadValidation.isValidDolphinRev

print("DownloadValidation.isValidDolphinRev")
check(DownloadValidation.isValidDolphinRev("2603a"), "typical rev")
check(DownloadValidation.isValidDolphinRev("2602-12-abc1234"), "hyphenated rev")
check(!DownloadValidation.isValidDolphinRev(""), "empty rejected")
check(!DownloadValidation.isValidDolphinRev("../../etc/passwd"), "path traversal rejected")
check(!DownloadValidation.isValidDolphinRev("2603a/../evil"), "slash rejected")
check(!DownloadValidation.isValidDolphinRev("2603 a"), "space rejected")
check(!DownloadValidation.isValidDolphinRev("rev?x=1"), "query char rejected")
check(!DownloadValidation.isValidDolphinRev(String(repeating: "a", count: 65)), "over length rejected")

// MARK: DownloadValidation.isValidSteamAppID

print("DownloadValidation.isValidSteamAppID")
check(DownloadValidation.isValidSteamAppID("3478870"), "typical app id")
check(DownloadValidation.isValidSteamAppID("1"), "single digit")
check(!DownloadValidation.isValidSteamAppID(""), "empty rejected")
check(!DownloadValidation.isValidSteamAppID("12 34"), "space rejected")
check(!DownloadValidation.isValidSteamAppID("-applaunch"), "flag-like rejected")
check(!DownloadValidation.isValidSteamAppID("12;rm -rf"), "injection-ish rejected")
check(!DownloadValidation.isValidSteamAppID(String(repeating: "9", count: 13)), "over length rejected")

// MARK: DownloadValidation.isSafePrefixName

print("DownloadValidation.isSafePrefixName")
check(DownloadValidation.isSafePrefixName("undertale_yellow"), "typical prefix name")
check(DownloadValidation.isSafePrefixName("steam"), "steam prefix")
check(!DownloadValidation.isSafePrefixName(""), "empty rejected")
check(!DownloadValidation.isSafePrefixName("../../etc"), "parent traversal rejected")
check(!DownloadValidation.isSafePrefixName("a/b"), "forward slash rejected")
check(!DownloadValidation.isSafePrefixName("a\\b"), "backslash rejected")
check(!DownloadValidation.isSafePrefixName(".."), "dotdot rejected")

// MARK: RetryPolicy

print("RetryPolicy")
check(RetryPolicy.backoffDelay(attempt: 0) == 0.5, "first backoff 0.5s")
check(RetryPolicy.backoffDelay(attempt: 1) == 1.0, "second backoff 1s")
check(RetryPolicy.backoffDelay(attempt: 2) == 2.0, "third backoff 2s")
check(RetryPolicy.backoffDelay(attempt: 10) == RetryPolicy.maxDelay, "backoff capped at maxDelay")
check(RetryPolicy.backoffDelay(attempt: -1) == RetryPolicy.baseDelay, "negative attempt → base")
check(RetryPolicy.isRetryable(urlErrorCode: .timedOut), "timeout retryable")
check(RetryPolicy.isRetryable(urlErrorCode: .networkConnectionLost), "connection lost retryable")
check(RetryPolicy.isRetryable(urlErrorCode: .notConnectedToInternet), "offline retryable")
check(!RetryPolicy.isRetryable(urlErrorCode: .badURL), "bad URL not retryable")
check(!RetryPolicy.isRetryable(urlErrorCode: .fileDoesNotExist), "404-ish not retryable")
check(!RetryPolicy.isRetryable(urlErrorCode: .userAuthenticationRequired), "auth not retryable")

check(EngineVersion.compare("4.0-beta2", "3.0-3") == .orderedDescending, "engine: 4.0 beta 2 above Gcenx 3.0-3")

// MARK: DataStorage (fake prefixes moved to another folder and back, one per platform)

do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("unported-datastorage-\(UUID().uuidString)")
    let prefix = root.appendingPathComponent("Prefixes/steam")
    let disk = root.appendingPathComponent("Volumes/FakeDisk")
    let steam = StoragePlace(path: prefix, folderName: "Unported Steam", subject: "Steam", contents: "Steam and its games")
    try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Game"),
                           withIntermediateDirectories: true)
    try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
    try fm.createDirectory(at: disk, withIntermediateDirectories: true)
    try "reg".write(to: prefix.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
    try Data(repeating: 7, count: 1_000_000).write(to: prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Game/data.bin"))
    try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
    try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/z:").path, withDestinationPath: "/")
    let before = DataStorage.tally(prefix)

    check(!steam.isExternal && steam.isAvailable, "steam storage: starts internal")
    let dest = try await steam.moveToExternal(into: disk)
    check(steam.isExternal, "steam storage: prefix path is now a link")
    check(dest.lastPathComponent == "Unported Steam", "steam storage: lands in “Unported Steam”")
    check(DataStorage.tally(dest).count == before.count, "steam storage: every entry copied")
    check((try? fm.destinationOfSymbolicLink(atPath: dest.appendingPathComponent("dosdevices/z:").path)) == "/",
          "steam storage: dosdevices links copied as links")
    check(fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Game/data.bin").path),
          "steam storage: games reachable through the usual path")
    check(!fm.fileExists(atPath: prefix.path + ".moving-out"), "steam storage: old copy removed")

    // Disk unplugged → unavailable, and moving again is refused.
    let unplugged = root.appendingPathComponent("Volumes/Unplugged")
    try fm.moveItem(at: disk, to: unplugged)
    check(!steam.isAvailable, "steam storage: unplugged disk detected")
    check(steam.unavailableMessage.contains("is not connected") && steam.unavailableMessage.contains("Steam and its games"),
          "steam storage: clear message")
    try fm.moveItem(at: unplugged, to: disk)

    var refused = false
    do { try await steam.moveToExternal(into: disk) } catch { refused = true }
    check(refused, "steam storage: no double move")

    // Remove while external: refused when unplugged, then folder and link both gone.
    try fm.moveItem(at: disk, to: unplugged)
    var removeRefused = false
    do { try await steam.remove() } catch { removeRefused = true }
    check(removeRefused, "steam remove: refused while the disk is unplugged")
    try fm.moveItem(at: unplugged, to: disk)
    try await steam.remove()
    check(!fm.fileExists(atPath: dest.path), "steam remove: external folder deleted")
    check((try? fm.destinationOfSymbolicLink(atPath: prefix.path)) == nil, "steam remove: link deleted")
    check(!steam.hasPrefix && !steam.isExternal, "steam remove: back to nothing installed")
    check((try? fm.contentsOfDirectory(atPath: disk.path))?.isEmpty == true, "steam remove: nothing left on the disk")

    // Remove while on the Mac.
    try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
    try "reg".write(to: prefix.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
    try await steam.remove()
    check(!fm.fileExists(atPath: prefix.path), "steam remove: local prefix deleted")
    check((try? fm.contentsOfDirectory(atPath: prefix.deletingLastPathComponent().path))?.isEmpty == true,
          "steam remove: no leftover next to the prefix")
    try await steam.remove()
    check(true, "steam remove: nothing installed is not an error")

} catch {
    check(false, "data storage: unexpected error \(error)")
}

// MARK: FullscreenFit

print("FullscreenFit")
// The Wine 11 option lives under the historical "X11 Driver" key but win32u applies it
// to every driver, winemac included. A typo here silently disables the fix.
check(FullscreenFit.emulateModesetArguments == ["reg", "add", #"HKCU\Software\Wine\X11 Driver"#,
                                                "/v", "EmulateModeset", "/t", "REG_SZ", "/d", "y", "/f"],
      "fullscreen: EmulateModeset written under X11 Driver")
check(FullscreenFit.sourceArguments(width: 2048, height: 1152) == ["-windowed", "-noborder", "-w", "2048", "-h", "1152"],
      "fullscreen: Source gets a borderless window at the screen size")
check(FullscreenFit.sourceArguments(width: 1512, height: 982) == ["-windowed", "-noborder", "-w", "1512", "-h", "982"],
      "fullscreen: works for a MacBook screen too")
check(FullscreenFit.sourceArguments(width: 0, height: 0).isEmpty, "fullscreen: no screen size, no arguments")
do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("unported-fullscreen-\(UUID().uuidString)")
    let tf2 = root.appendingPathComponent("Team Fortress 2")      // Source 2013, 64-bit: bin/x64
    let hl2 = root.appendingPathComponent("Half-Life 2")          // anniversary update: bin/win64
    let old = root.appendingPathComponent("Portal 2")             // 32-bit: bin
    let unity = root.appendingPathComponent("Cities Skylines II")
    for (dir, sub) in [(tf2, "bin/x64"), (hl2, "bin/win64"), (old, "bin"), (unity, "Cities2_Data")] {
        try fm.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
    }
    for (dir, sub) in [(tf2, "bin/x64"), (hl2, "bin/win64"), (old, "bin")] {
        try Data().write(to: dir.appendingPathComponent(sub).appendingPathComponent("shaderapidx9.dll"))
    }
    check(FullscreenFit.isSourceEngine(installDir: tf2), "fullscreen: TF2 (bin/x64) is Source")
    check(FullscreenFit.isSourceEngine(installDir: hl2), "fullscreen: HL2 (bin/win64) is Source")
    check(FullscreenFit.isSourceEngine(installDir: old), "fullscreen: 32-bit Source (bin) is Source")
    check(!FullscreenFit.isSourceEngine(installDir: unity), "fullscreen: a Unity game is not Source")
    check(FullscreenFit.steamGameArguments(installDir: tf2, width: 2048, height: 1152).count == 6,
          "fullscreen: Source Steam game gets the screen-size arguments")
    check(FullscreenFit.steamGameArguments(installDir: unity, width: 2048, height: 1152).isEmpty,
          "fullscreen: other Steam games get no arguments")
    check(FullscreenFit.steamGameArguments(installDir: nil, width: 2048, height: 1152).isEmpty,
          "fullscreen: unknown install folder, no arguments")
    try? fm.removeItem(at: root)
} catch {
    check(false, "fullscreen: unexpected error \(error)")
}

// MARK: MetalFXDLSS

print("MetalFXDLSS")
let dlssOn = MetalFXDLSS.environment(enabled: true, compatibility: false)
// Measured 2026-10-15 on Cities: Skylines II: without D3DM_ENABLE_METALFX the game never
// loads NGX (nvngx.dll); the NVIDIA identity is what games check before offering DLSS.
check(dlssOn["D3DM_ENABLE_METALFX"] == "1", "dlss: MetalFX translation enabled")
// D3DMetal reads "10DE" as decimal 10 (vendor 0x000a): the 0x prefix is load-bearing.
check(dlssOn["D3DM_VENDOR_ID"] == "0x10DE", "dlss: NVIDIA vendor id written in hex")
check(dlssOn["D3DM_DEVICE_ID"] == "0x2684", "dlss: RTX 4090 device id written in hex")
check(dlssOn["D3DM_DEVICE_DESCRIPTION"] == "NVIDIA GeForce RTX 4090", "dlss: adapter name")
check(MetalFXDLSS.environment(enabled: false, compatibility: false).isEmpty, "dlss: off leaves D3DMetal untouched")
check(MetalFXDLSS.environment(enabled: true, compatibility: true).isEmpty, "dlss: nothing under WineD3D compatibility mode")
let regOn = MetalFXDLSS.registryCommands(enabled: true)
check(regOn.count == 4 && regOn.allSatisfy { $0.prefix(3) == ["reg", "add", #"HKCU\Environment"#] && $0.last == "/f" },
      "dlss: on writes the four variables to HKCU\\Environment")
check(regOn.contains(["reg", "add", #"HKCU\Environment"#, "/v", "D3DM_VENDOR_ID", "/d", "0x10DE", "/f"]),
      "dlss: registry carries the hex vendor id")
let regOff = MetalFXDLSS.registryCommands(enabled: false)
check(regOff.count == 4 && regOff.allSatisfy { $0.prefix(3) == ["reg", "delete", #"HKCU\Environment"#] && $0.last == "/f" },
      "dlss: off removes the four variables")
check(MetalFXDLSS.marker(enabled: true) != MetalFXDLSS.marker(enabled: false), "dlss: one marker per state")
check(MetalFXDLSS.wineLib(forWineAt: "/E/wine/bin/wine64").path == "/E/wine/lib/wine", "dlss: engine lib folder from wine64")
// Wine 11 looks up the builtin of nvapi64.dll as "nvapi.dll"; Apple only ships nvapi64.
// Without it nvapi64 fails to initialise, D3DMetal wipes NGXCore\FullPath, DLSS greys out.
do {
    let fm = FileManager.default
    let lib = fm.temporaryDirectory.appendingPathComponent("unported-nvapi-\(UUID().uuidString)/wine/lib/wine")
    let win = lib.appendingPathComponent("x86_64-windows"), unix = lib.appendingPathComponent("x86_64-unix")
    let external = lib.deletingLastPathComponent().appendingPathComponent("external")
    for dir in [win, unix, external] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try Data("apple nvapi".utf8).write(to: win.appendingPathComponent("nvapi64.dll"))
    try Data().write(to: external.appendingPathComponent("libd3dshared.dylib"))
    try fm.createSymbolicLink(atPath: unix.appendingPathComponent("nvapi64.so").path,
                              withDestinationPath: "../../external/libd3dshared.dylib")
    check(MetalFXDLSS.ensureNVAPIBuiltin(wineLib: lib), "nvapi: repaired engine reports success")
    check((try? Data(contentsOf: win.appendingPathComponent("nvapi.dll"))) == Data("apple nvapi".utf8),
          "nvapi: nvapi.dll is a copy of Apple's nvapi64.dll")
    check((try? fm.destinationOfSymbolicLink(atPath: unix.appendingPathComponent("nvapi.so").path))
          == "../../external/libd3dshared.dylib", "nvapi: nvapi.so points where nvapi64.so points")
    check(MetalFXDLSS.ensureNVAPIBuiltin(wineLib: lib), "nvapi: second run is a no-op success")
    let bare = fm.temporaryDirectory.appendingPathComponent("unported-nvapi-\(UUID().uuidString)/wine/lib/wine")
    try fm.createDirectory(at: bare.appendingPathComponent("x86_64-windows"), withIntermediateDirectories: true)
    check(!MetalFXDLSS.ensureNVAPIBuiltin(wineLib: bare)
          && !fm.fileExists(atPath: bare.appendingPathComponent("x86_64-windows/nvapi.dll").path),
          "nvapi: engine without Apple's nvapi64 is left alone")
    try? fm.removeItem(at: lib.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
    try? fm.removeItem(at: bare.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
} catch {
    check(false, "nvapi: unexpected error \(error)")
}

// MARK: Info.plist privacy keys

// MARK: SteamConnectionLog / SteamGameProcessLog / PrefixDrives (Steam's own logs)

print("SteamConnectionLog")
let logOn = """
[2025-01-02 10:00:32] [Logging On, 4, 403] [U:1:12345678] RecvMsgClientLogOnResponse() : [U:1:12345678] 'OK'
[2025-01-02 10:00:32] [Logged On, 4, 403] [U:1:12345678] RecvMsgClientLogOnResponse() : processing complete
[2025-01-02 10:00:33] IPv6 UDP connectivity test (ipv6check-udp.steamserver.net / 2001:db8::1) - TIMEOUT
"""
let logOff = logOn + """
[2025-01-02 10:30:00] [Logged On, 4, 403] [U:1:12345678] LogOff()
[2025-01-02 10:30:00] [Logging Off, 4, 403] [U:1:12345678] AsyncDisconnect( bDontWaitOnTCPShutdown: false )
[2025-01-02 10:30:00] [Logging Off, 0, 403] [U:1:12345678] Log session ended
"""
check(SteamConnectionLog.state(ofLine: "[2025-01-02 10:00:32] [Logged On, 4, 403] [U:1:12345678] x") == "Logged On", "state parsed from a state line")
check(SteamConnectionLog.state(ofLine: "[2025-01-02 10:00:33] IPv6 UDP connectivity test - TIMEOUT") == nil, "no state on a plain line")
check(SteamConnectionLog.state(ofLine: "[2025-01-02 10:00:33] [U:1:12345678] odd") == nil, "a steam id is not a state")
check(SteamConnectionLog.lastState(in: logOn) == "Logged On", "last state ignores trailing plain lines")
check(SteamConnectionLog.isLoggedOn(logOn), "logged on after login")
check(!SteamConnectionLog.isLoggedOn(logOff), "not logged on after a normal logout")
check(!SteamConnectionLog.isLoggedOn(""), "empty log → not logged on")
check(SteamConnectionLog.containsFreshLogin(logOff), "a login in the appended text counts even if followed by a logout")
check(!SteamConnectionLog.containsFreshLogin("[2025-01-02 10:00:32] [Logged On, 4, 403] [U:1:12345678] LogOff()"), "a logout line alone is not a fresh login")
do {
    let fm = FileManager.default
    let url = fm.temporaryDirectory.appendingPathComponent("unported-conn-\(UUID().uuidString).txt")
    try (String(repeating: "[2025-01-02 10:00:00] [Connecting, 4, 0] [U:1:1] noise\n", count: 3000) + logOn)
        .write(to: url, atomically: true, encoding: .utf8)
    check(SteamConnectionLog.isLoggedOn(logAt: url), "file tail: logged on at the end of a long log")
    check(!SteamConnectionLog.isLoggedOn(logAt: url.appendingPathExtension("missing")), "missing log → not logged on")
    try? fm.removeItem(at: url)
} catch { check(false, "connection log fixture (\(error))") }

print("SteamGameProcessLog")
let gameLog = """
[2025-01-01 12:00:08] Client version: 1000000000
[2025-01-01 12:00:12] AppID 123450 adding PID 1000 as a tracked process ""C:\\Program Files (x86)\\Steam\\steamapps\\common\\My Game\\game.exe" -steam -windowed -noborder -w 1920 -h 1080"
[2025-01-01 12:00:13] SSGL: change [123450] LCT 3->0
[2025-01-01 12:45:00] AppID 123450 no longer tracking PID 1000, exit code 0
[2025-01-01 12:45:00] Remove 123450 from running list
"""
check(SteamGameProcessLog.events(for: "123450", in: gameLog) == [.started(executable: "game.exe"), .stopped], "start + stop for the app")
check(SteamGameProcessLog.events(for: "1234500", in: gameLog).isEmpty, "another app id (prefix of ours) sees nothing")
check(SteamGameProcessLog.events(for: "12345", in: gameLog).isEmpty, "a shorter app id sees nothing")
check(SteamGameProcessLog.events(for: "123450", in: String(gameLog.split(separator: "\n").prefix(3).joined(separator: "\n"))) == [.started(executable: "game.exe")], "only a start while the game runs")
check(SteamGameProcessLog.executableName(fromCommandLine: #""C:\\Games\\My Game\\game.exe" -x"#) == "game.exe", "quoted path with spaces")
check(SteamGameProcessLog.executableName(fromCommandLine: #"C:\\Games\\game.exe -x"#) == "game.exe", "unquoted path")
check(SteamGameProcessLog.executableName(fromCommandLine: "game.exe") == "game.exe", "bare name")

print("PrefixDrives")
check(PrefixDrives.isStale(name: "d:", destination: "/private/var/run/com.apple.security.cryptexd/mnt/x", exists: true), "cryptex drive is stale")
check(PrefixDrives.isStale(name: "f:", destination: "/Library/Developer/CoreSimulator/Volumes/iOS", exists: true), "simulator volume is stale")
check(!PrefixDrives.isStale(name: "i:", destination: "/Volumes/SWITCH SD", exists: true), "mounted /Volumes drive is kept")
check(PrefixDrives.isStale(name: "i:", destination: "/Volumes/SWITCH SD", exists: false), "unplugged /Volumes drive is dropped")
check(PrefixDrives.isStale(name: "d::", destination: "/dev/rdisk13s1", exists: false), "raw device of a gone disk is stale")
check(!PrefixDrives.isStale(name: "d::", destination: "/dev/rdisk13s1", exists: true), "raw device of a present disk is kept")
check(!PrefixDrives.isStale(name: "c:", destination: "/x/drive_c", exists: true), "c: is never touched")
check(!PrefixDrives.isStale(name: "z:", destination: "/nowhere", exists: false), "z: is never touched")
check(!PrefixDrives.isStale(name: "y:", destination: "/Users/me/Downloads/Game", exists: true), "y: (program folder) is kept")
check(!PrefixDrives.isStale(name: "com1", destination: "/dev/cu.x", exists: false), "non-drive entries are ignored")

// MARK: AntiCheat detection / SteamStore

print("AntiCheat")
typealias Entry = (name: String, isDir: Bool, rel: String)
let wtEntries: [Entry] = [("launcher.exe", false, "launcher.exe"), ("beac_wt_mlauncher.exe", false, "beac_wt_mlauncher.exe"),
                          ("aces_BE.exe", false, "aces_BE.exe"), ("win64", true, "win64"), ("aces.exe", false, "win64/aces.exe"),
                          ("BattlEye", true, "BattlEye"), ("BEService_x64.exe", false, "BattlEye/BEService_x64.exe")]
let wt = AntiCheat.detect(entries: wtEntries)
check(wt?.kind == .battlEye, "War Thunder folder → BattlEye")
check(wt?.markers == ["BattlEye/", "BattlEye/BEService_x64.exe", "aces_BE.exe", "beac_wt_mlauncher.exe"], "markers listed once, sorted")
let eac = AntiCheat.detect(entries: [("EasyAntiCheat", true, "EasyAntiCheat"), ("EasyAntiCheat_EOS_Setup.exe", false, "EasyAntiCheat/EasyAntiCheat_EOS_Setup.exe"),
                                     ("start_protected_game.exe", false, "start_protected_game.exe")])
check(eac?.kind == .easyAntiCheat, "EAC folder → Easy Anti-Cheat")
check(AntiCheat.detect(entries: [("tf_win64.exe", false, "tf_win64.exe"), ("bin", true, "bin"), ("shaderapidx9.dll", false, "bin/shaderapidx9.dll")]) == nil, "TF2 → nothing")
check(AntiCheat.detect(entries: [("Beacon.exe", false, "Beacon.exe"), ("BEAUTY_BE.txt", false, "BEAUTY_BE.txt")]) == nil, "look-alikes don't match")
check(AntiCheat.detect(entries: [("battleye", true, "battleye")])?.kind == .battlEye, "case-insensitive folder")
check(AntiCheat.detect(entries: [("BattlEye", false, "BattlEye")]) == nil, "a file named like the folder is not the folder")
// Unreal layout: EAC next to the game binary, deep in <Game>/Binaries/Win64 (Fortnite).
check(AntiCheat.shouldScan(rel: "FortniteGame", depth: 1), "scan: first level")
check(AntiCheat.shouldScan(rel: "FortniteGame/Binaries", depth: 2), "scan: Unreal Binaries")
check(AntiCheat.shouldScan(rel: "FortniteGame/Binaries/Win64", depth: 3), "scan: Unreal Win64")
check(!AntiCheat.shouldScan(rel: "FortniteGame/Content", depth: 2), "scan: data folders skipped")
check(!AntiCheat.shouldScan(rel: "FortniteGame/Binaries/Win64/EasyAntiCheat", depth: 4), "scan: no deeper than the platform folder")
check(!AntiCheat.shouldScan(rel: "a/b/Binaries", depth: 3), "scan: Binaries only at the first two levels")
do {
    let fm = FileManager.default
    let game = fm.temporaryDirectory.appendingPathComponent("unported-ue-\(UUID().uuidString)")
    try fm.createDirectory(at: game.appendingPathComponent("FortniteGame/Binaries/Win64/EasyAntiCheat"), withIntermediateDirectories: true)
    try fm.createDirectory(at: game.appendingPathComponent("FortniteGame/Content/Paks"), withIntermediateDirectories: true)
    let found = AntiCheat.detect(installDir: game)
    check(found?.kind == .easyAntiCheat && found?.markers == ["FortniteGame/Binaries/Win64/EasyAntiCheat/"],
          "Unreal game folder → Easy Anti-Cheat found in Binaries/Win64")
    try? fm.removeItem(at: game)
} catch {
    check(false, "Unreal detection: unexpected error \(error)")
}
// Native macOS Steam library: an anti-cheat game installed there is launched natively.
do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("unported-native-steam-\(UUID().uuidString)")
    let extra = root.appendingPathComponent("ExtraLib")
    try? FileManager.default.createDirectory(at: root.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: extra.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func manifest(_ id: String, flags: Int) -> String { "\"AppState\"\n{\n\t\"appid\"\t\t\"\(id)\"\n\t\"StateFlags\"\t\t\"\(flags)\"\n}\n" }
    try? manifest("236390", flags: 4).write(to: extra.appendingPathComponent("steamapps/appmanifest_236390.acf"), atomically: true, encoding: .utf8)
    try? manifest("440", flags: 1026).write(to: root.appendingPathComponent("steamapps/appmanifest_440.acf"), atomically: true, encoding: .utf8)
    try? "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"\(extra.path)\"\n\t}\n}\n"
        .write(to: root.appendingPathComponent("steamapps/libraryfolders.vdf"), atomically: true, encoding: .utf8)
    check(NativeSteamLibrary.isInstalled(appID: "236390", steamRoot: root), "native Steam: game in an extra library folder is found")
    check(!NativeSteamLibrary.isInstalled(appID: "440", steamRoot: root), "native Steam: a game still downloading is not installed")
    check(!NativeSteamLibrary.isInstalled(appID: "949230", steamRoot: root), "native Steam: no manifest, not installed")
    check(!NativeSteamLibrary.isInstalled(appID: "../440", steamRoot: root), "native Steam: invalid app id rejected")
    check(NativeSteamLibrary.fullyInstalled(manifest: manifest("1", flags: 6)) && !NativeSteamLibrary.fullyInstalled(manifest: "garbage"), "native Steam: StateFlags bit 4")
}
check(AntiCheat.matches("BEService_x64.exe", pattern: "BEService*.exe"), "glob infix")
check(AntiCheat.matches("game_be.exe", pattern: "*_BE.exe"), "glob prefix wildcard")
check(!AntiCheat.matches("game_be.exe.bak", pattern: "*_BE.exe"), "glob anchored at the end")
check(AntiCheat.matches("beac_wt_mlauncher.exe", pattern: "beac_*.exe"), "glob prefix + suffix")
check(!AntiCheat.matches("beac.exe", pattern: "beac_*.exe"), "glob needs the literal prefix")
do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("unported-anticheat-\(UUID().uuidString)")
    try fm.createDirectory(at: root.appendingPathComponent("win64"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("BattlEye"), withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent("BattlEye/BEService_x64.exe"))
    try Data().write(to: root.appendingPathComponent("win64/aces.exe"))
    check(AntiCheat.detect(installDir: root)?.kind == .battlEye, "real folder scan finds BattlEye one level down")
    try fm.createDirectory(at: root.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent("a/b/c/BEClient_x64.dll"))
    try? fm.removeItem(at: root.appendingPathComponent("BattlEye"))
    check(AntiCheat.detect(installDir: root) == nil, "three levels down is out of scope")
    try? fm.removeItem(at: root)
} catch { check(false, "anticheat fixture (\(error))") }

print("SteamStore")
let storeJSON = #"{"236390":{"success":true,"data":{"platforms":{"windows":true,"mac":true,"linux":true}}}}"#.data(using: .utf8)!
check(SteamStore.macAvailable(inStoreJSON: storeJSON, appID: "236390") == true, "mac version present")
let storeNoMac = #"{"440":{"success":true,"data":{"platforms":{"windows":true,"mac":false,"linux":true}}}}"#.data(using: .utf8)!
check(SteamStore.macAvailable(inStoreJSON: storeNoMac, appID: "440") == false, "no mac version")
check(SteamStore.macAvailable(inStoreJSON: #"{"1":{"success":false}}"#.data(using: .utf8)!, appID: "1") == nil, "unknown app → nil")
check(SteamStore.macAvailable(inStoreJSON: Data("nope".utf8), appID: "1") == nil, "garbage → nil")

print("SteamClientAction")
// A running client is shown, never offered as a launch (a 2nd Windows client breaks Steam's IPC).
check(SteamClientAction(isRunning: false) == .launch && SteamClientAction(isRunning: true) == .show,
      "steam button: running maps to show, stopped to launch")
check(SteamClientAction.launch.title(windowsClient: true) == "Launch Steam (Windows)", "steam button: Windows launch label")
check(SteamClientAction.show.title(windowsClient: true) == "Show Steam (Windows)", "steam button: Windows show label")
check(SteamClientAction.launch.title(windowsClient: false) == "Launch Steam", "steam button: native launch label")
check(SteamClientAction.show.title(windowsClient: false) == "Show Steam", "steam button: native show label")
check(SteamClientAction.launch.systemImage == "play.fill" && SteamClientAction.show.systemImage != "play.fill",
      "steam button: play symbol only for a launch")

print("SteamClientWindow")
check(SteamClientWindow.isClientExecutable("steam.exe") && SteamClientWindow.isClientExecutable("SteamWebHelper.exe"),
      "steam window: client executables, any case")
check(!SteamClientWindow.isClientExecutable("SteamService.exe") && !SteamClientWindow.isClientExecutable("tf_win64.exe")
      && !SteamClientWindow.isClientExecutable("Steam"),
      "steam window: service, games and native Steam excluded")
check(SteamClientWindow.isClient(localizedName: "steamwebhelper.exe", executableName: "wine"),
      "steam window: a Wine process is recognised by its display name, its executable being the Wine loader")
check(!SteamClientWindow.isClient(localizedName: "Cities2.exe", executableName: "wine")
      && !SteamClientWindow.isClient(localizedName: nil, executableName: "wine"),
      "steam window: a game or an unnamed Wine process is not the Steam client")
do {
    // KERN_PROCARGS2 as the kernel lays it out: argc, exec path, NUL padding, argv.
    func procArgs(_ exec: String, _ argv: [String]) -> [UInt8] {
        var b: [UInt8] = [UInt8(argv.count), 0, 0, 0] + Array(exec.utf8) + [0, 0, 0, 0]
        for a in argv { b += Array(a.utf8) + [0] }
        return b
    }
    let host = "/Users/x/Library/Application Support/Unported/WineHost/Unported.app/Contents/MacOS/wine"
    check(SteamClientWindow.windowsImageName(procArgs: procArgs(host, [#"C:\Program Files (x86)\Steam\steam.exe"#])) == "steam.exe",
          "steam window: Windows name read from argv[0]")
    check(SteamClientWindow.windowsImageName(procArgs: procArgs(host, [#"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe"#, "--type=gpu"])) == "steamwebhelper.exe",
          "steam window: arguments after argv[0] ignored")
    check(SteamClientWindow.windowsImageName(procArgs: [1, 0, 0, 0] + Array("/bin/x".utf8)) == nil
          && SteamClientWindow.windowsImageName(procArgs: [1, 0]) == nil,
          "steam window: truncated buffer gives nil")
    check(SteamClientWindow.isClient(localizedName: "Unported", executableName: "wine", windowsName: "steam.exe"),
          "steam window: a Wine process run from the Unported host is recognised by its Windows name")
    check(!SteamClientWindow.isClient(localizedName: "Unported", executableName: "wine", windowsName: "tf_win64.exe"),
          "steam window: a game run from the Unported host is not the Steam client")
}

print("WineHost")
do {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("unported-winehost-\(getpid())")
    defer { try? fm.removeItem(at: tmp) }
    // A miniature engine with the real layout.
    let root = tmp.appendingPathComponent("Engine/wine")
    let unix = root.appendingPathComponent("lib/wine/x86_64-unix")
    for d in ["bin", "share/wine", "lib/external", "lib/wine/x86_64-windows", "lib/wine/i386-windows"] {
        try? fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
    }
    try? fm.createDirectory(at: unix, withIntermediateDirectories: true)
    for f in ["wine", "ntdll.so", "winemac.so", "win32u.so"] {
        fm.createFile(atPath: unix.appendingPathComponent(f).path, contents: Data(f.utf8))
    }
    fm.createFile(atPath: root.appendingPathComponent("bin/wine").path, contents: Data())
    try? fm.createSymbolicLink(atPath: root.appendingPathComponent("bin/wine64").path, withDestinationPath: "wine")
    fm.createFile(atPath: root.appendingPathComponent("lib/libMoltenVK.dylib").path, contents: Data())

    check(WineHost.engineRoot(forLauncher: root.appendingPathComponent("bin/wine64").path)?.path == root.path,
          "host: engine found from bin/wine64")
    check(WineHost.engineRoot(forLauncher: "/usr/bin/pkill") == nil
          && WineHost.engineRoot(forLauncher: unix.appendingPathComponent("wine").path) == nil,
          "host: other executables are not routed")

    let bundle = tmp.appendingPathComponent("WineHost/Unported.app")
    let loader = WineHost.loader(forEngine: root, bundle: bundle, identifier: "io.github.armans201.unported")
    let macOS = bundle.appendingPathComponent("Contents/MacOS")
    func ino(_ u: URL) -> ino_t { var st = stat(); lstat(u.path, &st); return st.st_ino }
    func isLink(_ u: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil }
    check(loader?.path == macOS.appendingPathComponent("wine").path, "host: loader inside Contents/MacOS")
    check(ino(macOS.appendingPathComponent("wine")) == ino(unix.appendingPathComponent("wine"))
          && ino(macOS.appendingPathComponent("ntdll.so")) == ino(unix.appendingPathComponent("ntdll.so"))
          && !isLink(macOS.appendingPathComponent("ntdll.so")),
          "host: wine and ntdll.so are hard links (realpath stays in the bundle)")
    check(isLink(macOS.appendingPathComponent("winemac.so")) && isLink(macOS.appendingPathComponent("x86_64-windows"))
          && isLink(macOS.appendingPathComponent("i386-windows")) && isLink(macOS.appendingPathComponent("x86_64-unix")),
          "host: unix modules and arch folders linked into the flat dll dir")
    check(isLink(bundle.appendingPathComponent("bin")) && isLink(bundle.appendingPathComponent("share"))
          && isLink(bundle.appendingPathComponent("external")) && isLink(bundle.appendingPathComponent("libMoltenVK.dylib"))
          && !fm.fileExists(atPath: bundle.appendingPathComponent("wine").path),
          "host: bundle root mirrors the engine's lib, bin and share")
    let plist = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
    check(plist?["CFBundleIdentifier"] as? String == "io.github.armans201.unported" && plist?["CFBundleVersion"] as? String == "0",
          "host: Unported's identifier, lowest version")
    check(WineHost.isCurrent(bundle: bundle, engine: root, identifier: "io.github.armans201.unported"),
          "host: fresh bundle is current")
    // Privacy descriptions copied into the host (TCC asks the host, not Unported).
    let mic = ["NSMicrophoneUsageDescription": "microphone for voice chat"]
    check(!WineHost.isCurrent(bundle: bundle, engine: root, identifier: "io.github.armans201.unported", usageDescriptions: mic),
          "host: a bundle without Unported's privacy descriptions is stale")
    _ = WineHost.loader(forEngine: root, bundle: bundle, identifier: "io.github.armans201.unported", usageDescriptions: mic)
    let withMic = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
    check(withMic?["NSMicrophoneUsageDescription"] as? String == "microphone for voice chat"
          && WineHost.isCurrent(bundle: bundle, engine: root, identifier: "io.github.armans201.unported", usageDescriptions: mic),
          "host: microphone description carried into the host plist")
    _ = WineHost.loader(forEngine: root, bundle: bundle, identifier: "io.github.armans201.unported", usageDescriptions: [:])
    check(!WineHost.isCurrent(bundle: bundle, engine: root, identifier: "com.other"),
          "host: another identifier forces a rebuild")

    // Engine replaced (new install): new inode for ntdll.so → rebuilt on next launch.
    try? fm.removeItem(at: unix.appendingPathComponent("ntdll.so"))
    fm.createFile(atPath: unix.appendingPathComponent("ntdll.so").path, contents: Data("new".utf8))
    check(!WineHost.isCurrent(bundle: bundle, engine: root, identifier: "io.github.armans201.unported"),
          "host: replaced engine file detected")
    _ = WineHost.loader(forEngine: root, bundle: bundle, identifier: "io.github.armans201.unported")
    check(ino(macOS.appendingPathComponent("ntdll.so")) == ino(unix.appendingPathComponent("ntdll.so")),
          "host: rebuilt on the new engine")

    // route(): the engine launcher is swapped and WINEDLLPATH dropped; others untouched.
    let p = Process()
    p.executableURL = root.appendingPathComponent("bin/wine64")
    p.environment = ["WINEDLLPATH": "/x", "WINEPREFIX": "/p"]
    p.arguments = ["start", "steam.exe"]
    WineHost.route(p, bundle: bundle, identifier: "io.github.armans201.unported")
    check(p.executableURL?.path == macOS.appendingPathComponent("wine").path && p.arguments == ["start", "steam.exe"],
          "host: route runs the host loader with the same arguments")
    check(p.environment?["WINEDLLPATH"] == nil && p.environment?["WINEPREFIX"] == "/p",
          "host: route drops WINEDLLPATH only")
    let other = Process()
    other.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    other.environment = ["WINEDLLPATH": "/x"]
    WineHost.route(other, bundle: bundle, identifier: "io.github.armans201.unported")
    check(other.executableURL?.path == "/usr/bin/pgrep" && other.environment?["WINEDLLPATH"] == "/x",
          "host: route leaves other processes alone")
}

do {
    typealias W = SteamClientWindow.Window
    let main = W(ownerPID: 20, layer: 0, width: 1280, height: 800, isOnScreen: true)
    let tray = W(ownerPID: 10, layer: 0, width: 400, height: 300, isOnScreen: true)
    let tooltip = W(ownerPID: 10, layer: 0, width: 300, height: 24, isOnScreen: true)
    let floating = W(ownerPID: 10, layer: 3, width: 1920, height: 1080, isOnScreen: true)
    let game = W(ownerPID: 99, layer: 0, width: 2560, height: 1440, isOnScreen: true)
    let minimized = W(ownerPID: 10, layer: 0, width: 1600, height: 900, isOnScreen: false)
    let pids: Set<Int32> = [10, 20]
    check(SteamClientWindow.ownerToActivate(windows: [tray, main, game], clientPIDs: pids) == 20,
          "steam window: largest client window wins, game ignored")
    check(SteamClientWindow.ownerToActivate(windows: [tooltip, floating, game], clientPIDs: pids) == nil,
          "steam window: tooltips, other layers and non-client windows ignored")
    check(SteamClientWindow.ownerToActivate(windows: [minimized, main], clientPIDs: pids) == 20,
          "steam window: on-screen window preferred over a larger minimized one")
    check(SteamClientWindow.ownerToActivate(windows: [minimized], clientPIDs: pids) == 10,
          "steam window: minimized window used when nothing is on screen")
    check(SteamClientWindow.ownerToActivate(windows: [], clientPIDs: pids) == nil,
          "steam window: none while Steam is still starting")
}

print("Info.plist")
// TCC looks up the usage string in the *responsible* app, which is Unported for every Wine
// process it starts (and for the games Steam spawns); WineHost copies it into the host
// bundle too, in case TCC asks the host itself. Without it, the first game that
// opens the microphone (TF2 voice chat when joining a server) is "crashed" by TCC,
// which under Wine leaves its main thread waiting forever: the game freezes.
do {
    let plist = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: URL(fileURLWithPath: "Info.plist")), format: nil) as? [String: Any]
    let mic = plist?["NSMicrophoneUsageDescription"] as? String ?? ""
    check(!mic.isEmpty, "info.plist: microphone usage description present")
} catch {
    check(false, "info.plist: unreadable (\(error))")
}

// MARK: Extensions

print("ExtensionManifest")
do {
    var info: [String: Any] = ["UnportedExtensionAPIVersion": 1, "CFBundleIdentifier": "io.github.armans201.unported.ext.demo",
                               "CFBundleExecutable": "Demo", "UnportedExtensionTitle": "Demo Tool"]
    let valid = try? ExtensionManifest(info: info)
    check(valid?.title == "Demo Tool" && valid?.symbol == "puzzlepiece.extension", "ext: valid manifest and defaults")

    func problem(_ i: [String: Any]) -> ExtensionManifest.Problem? {
        do { _ = try ExtensionManifest(info: i); return nil } catch { return error as? ExtensionManifest.Problem }
    }
    info["UnportedExtensionAPIVersion"] = 2
    check(problem(info) == .unsupportedAPI(2), "ext: newer API refused")
    info["UnportedExtensionAPIVersion"] = 1
    for bad in ["../evil", "a/b", ".hidden", "a..b", ""] {
        info["CFBundleIdentifier"] = bad
        check(problem(info) == .invalidIdentifier, "ext: identifier refused (\(bad))")
    }
    info["CFBundleIdentifier"] = "io.github.armans201.unported.ext.demo"
    info["CFBundleExecutable"] = "../../bin/sh"
    check(problem(info) != nil, "ext: executable cannot leave the bundle")
    info["CFBundleExecutable"] = "Demo"
    info["UnportedExtensionTitle"] = nil
    check(problem(info) == .missingField("UnportedExtensionTitle"), "ext: title required")
}

// MARK: SwitchOwnership

print("SwitchOwnership")
do {
    let exts: Set<String> = ["nsp", "xci", "nca", "nro", "nso"]
    let urls = ["/g/A.xci", "/g/setup.exe", "/g/B.NSP", "/g/c.sfc"].map { URL(fileURLWithPath: $0) }
    let s = SwitchOwnership.split(urls, switchExtensions: exts)
    check(s.switchGames.map(\.lastPathComponent) == ["A.xci", "B.NSP"], "Switch games held back, case-insensitive, order kept")
    check(s.others.map(\.lastPathComponent) == ["setup.exe", "c.sfc"], "other files added at once")
    check(SwitchOwnership.split([URL(fileURLWithPath: "/g/x.exe")], switchExtensions: exts).switchGames.isEmpty,
          "no Switch game, no confirmation")
    check(SwitchOwnership.title(count: 1) == "Add this Switch game?", "singular title")
    check(SwitchOwnership.title(count: 3) == "Add these 3 Switch games?", "plural title")
    check(SwitchOwnership.message(names: ["A.xci"]).hasPrefix("“A.xci”"), "one game: its name is shown")
    check(!SwitchOwnership.message(names: ["A.xci", "B.nsp"]).contains("“"), "several games: no name list")
    check(SwitchOwnership.refuseLabel(count: 2) == "Don’t Add Them", "plural refusal")
}

// MARK: InstallerWindow

print("InstallerWindow")
do {
    check(InstallerWindow.isWine(executableName: "wine", windowsName: "setup.tmp")
          && InstallerWindow.isWine(executableName: "whatever", windowsName: "Setup.EXE"),
          "installer: Wine loader or .exe name recognised")
    check(!InstallerWindow.isWine(executableName: "Safari", windowsName: "Safari")
          && !InstallerWindow.isWine(executableName: nil, windowsName: nil),
          "installer: a macOS app is not Wine")
    func window(_ id: UInt32, pid: Int32 = 7, layer: Int = 0, side: Double = 300, shown: Bool = true) -> SteamClientWindow.Window {
        .init(ownerPID: pid, layer: layer, width: side, height: side, isOnScreen: shown, id: id)
    }
    let all = [window(1, pid: 9), window(2, shown: false), window(3, side: 1), window(4, layer: 25), window(5), window(6)]
    check(InstallerWindow.new(in: all, installerPIDs: [7], seen: []).map(\.id) == [5, 6],
          "installer: only its visible dialogs, front to back")
    check(InstallerWindow.new(in: all, installerPIDs: [7], seen: [5]).map(\.id) == [6],
          "installer: a window already brought forward is left alone")
    let ours = window(9, pid: 1), dialog = window(5)
    check(InstallerWindow.isBehindUs(dialog, in: [ours, dialog], ourPID: 1)
          && !InstallerWindow.isBehindUs(dialog, in: [dialog, ours], ourPID: 1),
          "installer: hidden only when our window is in front of it")
    check(!InstallerWindow.isBehindUs(dialog, in: [window(8, pid: 1, side: 1), window(7, pid: 3), dialog], ourPID: 1),
          "installer: another app's window or a tiny one of ours doesn't count")
}

// MARK: InstalledPrograms

print("InstalledPrograms")
do {
    let fm = FileManager.default
    let prefix = fm.temporaryDirectory.appendingPathComponent("unported-programs-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: prefix) }
    /// A minimal Windows executable: DOS header, Wine's marker or not, subsystem, size.
    func program(_ path: String, wine: Bool = false, console: Bool = false, size: Int = 1000) {
        var b = [UInt8](repeating: 0, count: size)
        b[0] = 0x4D; b[1] = 0x5A; b[0x3C] = 0x80
        if wine { b.replaceSubrange(0x40..<0x50, with: Array("Wine builtin DLL".utf8)) }
        b[0x80] = 0x50; b[0x81] = 0x45
        b[0x80 + 24 + 68] = console ? 3 : 2
        let url = prefix.appendingPathComponent("drive_c/" + path)
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(b).write(to: url)
    }
    func names() -> [String] { InstalledPrograms.find(in: prefix).map(\.lastPathComponent) }

    program("Program Files/Windows NT/Accessories/wordpad.exe", wine: true, size: 9000)
    program("Program Files (x86)/Internet Explorer/iexplore.exe", wine: true, size: 9000)
    program("windows/system32/tool.exe")
    check(names().isEmpty, "Wine's own programs are never offered")

    program("users/crossover/AppData/Local/Programs/Demo/demo.exe", console: true, size: 5000)
    program("users/crossover/AppData/Local/Programs/Demo/demow.exe", size: 5000)
    program("users/crossover/AppData/Local/Programs/Demo/unins000.exe", size: 7000)
    program("users/crossover/AppData/Local/Temp/is-1.tmp/helper.exe", size: 8000)
    check(names() == ["demow.exe", "demo.exe"], "per-user install found, windowed program first, no uninstaller or temporary file")

    program("Program Files/Game/game.exe", size: 6000)
    program("GOG Games/Other/other.exe", size: 5500)
    check(names() == ["game.exe", "other.exe", "demow.exe", "demo.exe"], "Program Files and folders on C: found, largest first")
}

// MARK: WinePrefix.waitUntilIdle

print("WinePrefix")
do {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("unported-prefix-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: tmp) }
    let prefix = tmp.appendingPathComponent("prefix")
    try! fm.createDirectory(at: prefix, withIntermediateDirectories: true)
    /// An engine `bin` folder whose `wineserver` is this shell script.
    func fakeEngine(_ name: String, _ script: String) -> String {
        let bin = tmp.appendingPathComponent("\(name)/bin")
        try! fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appendingPathComponent("wineserver")
        try! ("#!/bin/sh\n" + script).write(to: server, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        return bin.appendingPathComponent("wine64").path
    }

    let normal = fakeEngine("normal", "sleep 0.5; echo \"$1\" > \"$WINEPREFIX/idle\"\n")
    let idle = await WinePrefix.waitUntilIdle(prefix, winePath: normal)
    let seen = try? String(contentsOf: prefix.appendingPathComponent("idle"), encoding: .utf8)
    check(idle && seen == "-w\n", "returns once `wineserver -w` is over, on the right prefix")

    let stuck = fakeEngine("stuck", "exec sleep 20\n")
    let start = Date()
    let gaveUp = await !WinePrefix.waitUntilIdle(prefix, winePath: stuck, timeout: 0.5)
    check(gaveUp && Date().timeIntervalSince(start) < 5, "a server that never stops doesn't block the launch")

    let missing = await WinePrefix.waitUntilIdle(prefix, winePath: tmp.appendingPathComponent("none/bin/wine64").path)
    check(!missing, "no wineserver in the engine: reported, no crash")
}

// MARK: SteamClientExit (the spawned steam.exe exits, Steam restarts itself)

print("SteamClientExit")
do {
    /// A Steam that shows up again after `n` looks.
    final class Looks: @unchecked Sendable { var n: Int; init(_ n: Int) { self.n = n }
        func running() -> Bool { n -= 1; return n < 0 } }

    let late = Looks(5)
    let back = await SteamClientExit.isBack(exitCode: 42, every: .milliseconds(10)) { late.running() }
    check(back, "code 42 (restart after an update): waits for the new steam.exe")

    let gone = Looks(5)
    let closed = await !SteamClientExit.isBack(exitCode: 0, every: .milliseconds(10)) { gone.running() }
    check(closed && gone.n == 4, "any other code: a single look, as before")

    let start = Date()
    let never = await !SteamClientExit.isBack(exitCode: 42, every: .milliseconds(10), restartGrace: 0.3) { false }
    check(never && Date().timeIntervalSince(start) < 3, "code 42 with no Steam afterwards: gives up")
}

// MARK: CustomLogo (the image chosen as a tile's logo)

print("CustomLogo")
do {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("unported-logo-\(UUID().uuidString)")
    let logos = tmp.appendingPathComponent("Logos")
    let desktop = tmp.appendingPathComponent("Desktop")
    try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    func names() -> [String] { ((try? fm.contentsOfDirectory(atPath: logos.path)) ?? []).sorted() }
    func bytes(_ path: String?) -> Data? { path.flatMap { fm.contents(atPath: $0) } }

    let game = UUID(), other = UUID()
    let shot = desktop.appendingPathComponent("Capture d\u{2019}e\u{301}cran.PNG")
    try Data("one".utf8).write(to: shot)

    let first = CustomLogo.keep(shot.path, for: game, in: logos)
    let kept = CustomLogo.keep(shot.path, for: other, in: logos)
    try fm.removeItem(at: shot)
    check(bytes(first) == Data("one".utf8), "the logo survives the deletion of the chosen image")
    check(first.hasSuffix(".png"), "the copy keeps the image's extension")
    check(CustomLogo.keep(first, for: game, in: logos) == first && names().count == 2,
          "a logo already kept is left alone at the next launch")

    let art = desktop.appendingPathComponent("art.jpg")
    try Data("two".utf8).write(to: art)
    let second = CustomLogo.keep(art.path, for: game, in: logos)
    check(second != first && bytes(second) == Data("two".utf8), "a new logo gets a new path (images are cached by path)")
    check(bytes(first) == nil && bytes(kept) != nil, "the replaced copy is removed, not another game's")

    check(CustomLogo.keep(shot.path, for: game, in: logos) == shot.path && bytes(second) != nil,
          "a missing image (unplugged disk): path unchanged, nothing removed")

    CustomLogo.forget(game, in: logos)
    check(bytes(second) == nil && bytes(kept) != nil && fm.fileExists(atPath: art.path),
          "reset: only this game's copy goes, never the chosen image")
}

print("")
if failures == 0 { print("All tests passed ✅"); exit(0) }
else { print("\(failures) test(s) failed ❌"); exit(1) }
