import XCTest

@testable import WallpaperMachine

/// Temporary: what each line of SteamCMD output does to a run today, read through the
/// downloader's temporary output seam, so the ladder in `consumeLine` can be replaced by a reading
/// and its reducers and compared against this table. Deleted with the seam once the reading has
/// tests of its own.
@MainActor
final class DownloaderOutputCharacterizationTests: XCTestCase {
  /// The run the output arrives in: an item or the shared assets, signing in or already signed in.
  private enum Run {
    case item, itemSignedIn, assets, assetsSignedIn

    var kind: WorkshopDownloader.RunKind { self == .assets || self == .assetsSignedIn ? .assets : .item("123456") }
    var authenticating: Bool { self == .item || self == .assets }
  }

  /// Output handed to a fresh run, and what it changed: every fact the line left different.
  private struct Row {
    let name: String
    let chunks: [String]
    let run: Run
    let changes: [String: String]

    init(_ name: String, _ chunks: [String], _ run: Run, _ changes: [String: String] = [:]) {
      self.name = name
      self.chunks = chunks
      self.run = run
      self.changes = changes
    }
  }

  private let rows: [Row] = [
    // The Steam Guard method a whole line names while signing in.
    Row("method: email", ["a code was sent to your email address\n"], .item, ["method": "emailCode"]),
    Row("method: unfinished line", ["a code was sent to your email address"], .item),
    Row("method: signed in", ["a code was sent to your email address\n"], .itemSignedIn),
    Row("method: authenticator", ["use the steam guard mobile authenticator\n"], .item, ["method": "authenticatorCode"]),
    Row("method: two-factor", ["two-factor authentication is on\n"], .item, ["method": "authenticatorCode"]),
    Row("method: email before mobile", ["send the code to email instead of the mobile app\n"], .item, ["method": "emailCode"]),

    // A sign-in elsewhere.
    Row("conflict: whole", ["logged in elsewhere\n"], .item,
        ["failure": "sessionConflict conflict", "conflict": "true", "authFailed": "true"]),
    Row("conflict: unfinished", ["logged in elsewhere"], .item,
        ["failure": "sessionConflict conflict", "conflict": "true", "authFailed": "true"]),
    Row("conflict: from another, signed in", ["account logged in from another computer\n"], .itemSignedIn,
        ["failure": "sessionConflict conflict", "conflict": "true"]),
    Row("conflict: one word", ["result: loggedinelsewhere\n"], .itemSignedIn,
        ["failure": "sessionConflict conflict", "conflict": "true"]),
    Row("conflict before a reason", ["failed (loggedinelsewhere)\n"], .itemSignedIn,
        ["failure": "sessionConflict conflict", "conflict": "true"]),

    // A reason in brackets, or a timeout downloading an item.
    Row("reason: whole, signing in", ["logging in user to steam public...failed (timeout)\n"], .item,
        ["failure": "final connection", "authFailed": "true"]),
    Row("reason: unfinished", ["logging in user to steam public...failed (timeout)"], .item,
        ["failure": "final connection", "authFailed": "true"]),
    Row("reason: signed in", ["failed (timeout)\n"], .itemSignedIn, ["failure": "transient connection"]),
    Row("reason: no closing bracket yet", ["failed (time"], .item),
    Row("reason: in pieces", ["failed (time", "out)\n"], .itemSignedIn, ["failure": "transient connection"]),
    Row("reason: rate limited", ["failed (ratelimitexceeded)\n"], .item,
        ["failure": "final rateLimited", "rateLimit": "true", "authFailed": "true"]),
    Row("reason before a whole-line failure: download item", ["error! download item 123456 failed (timeout)\n"],
        .itemSignedIn, ["failure": "transient dropped"]),
    Row("transfer: downloading item", ["downloading item 123456 failed (timeout)\n"], .itemSignedIn,
        ["failure": "transient dropped"]),
    Row("transfer: app '431960'", ["error! app '431960' failed (timeout)\n"], .itemSignedIn,
        ["failure": "transient dropped"]),
    Row("transfer: app 431960", ["app 431960 update failed (timeout)\n"], .itemSignedIn, ["failure": "transient dropped"]),
    Row("transfer: depot", ["depot download failed (timeout)\n"], .itemSignedIn, ["failure": "transient dropped"]),
    Row("transfer: install app", ["install app failed (timeout)\n"], .itemSignedIn, ["failure": "transient dropped"]),
    Row("transfer: unknown reason, item", ["error! download item 123456 failed (missing content)\n"], .itemSignedIn,
        ["failure": "final generic"]),
    Row("transfer: unknown reason, assets", ["error! download item 123456 failed (missing content)\n"], .assetsSignedIn,
        ["failure": "final assets"]),
    Row("transfer: denied reason", ["error! download item 123456 failed (access denied)\n"], .itemSignedIn,
        ["failure": "final denied"]),
    Row("transfer: credentials reason", ["downloading item 123456 failed (invalid password)\n"], .itemSignedIn,
        ["failure": "final credentials"]),
    Row("timeout without brackets", ["error! timeout downloading item 123456\n"], .itemSignedIn,
        ["failure": "transient dropped"]),
    Row("timeout without brackets: unfinished", ["error! timeout downloading item 123456"], .item,
        ["failure": "final dropped", "authFailed": "true"]),
    Row("timeout phrase with nothing after it", ["error! timeout downloading item\n"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Workshop files…"]),
    Row("reason on a rejected saved sign-in", ["failed (invalid cached credentials)\n"], .item,
        ["cached": "true", "failure": "final cachedCredentials", "authFailed": "true"]),
    Row("reason while Steam Guard waits", ["steam guard code:", "\nfailed (access denied)\n"], .item,
        ["phase": "signingIn", "status": "Enter the code from Steam Guard or your email", "failure": "final steamGuard",
         "authFailed": "true"]),
    Row("reason with nothing waiting", ["failed (access denied)\n"], .item, ["failure": "final unknown", "authFailed": "true"]),

    // Failures judged only on a whole line.
    Row("denied: no subscription", ["no subscription\n"], .item, ["failure": "final denied", "authFailed": "true"]),
    Row("denied: unfinished", ["no subscription"], .item),
    Row("denied: does not own", ["this account does not own the app\n"], .itemSignedIn, ["failure": "final denied"]),
    Row("denied: access denied, signed in", ["access denied\n"], .itemSignedIn, ["failure": "final denied"]),
    Row("denied: access denied while signing in", ["access denied\n"], .item),
    Row("denied: access denied, unfinished", ["access denied"], .itemSignedIn),
    Row("download: error", ["error! download item 123456 failed\n"], .itemSignedIn, ["failure": "final generic"]),
    Row("download: error, unfinished", ["error! download item 123456 failed"], .itemSignedIn),
    Row("download: failed to download", ["failed to download the item\n"], .item,
        ["failure": "final generic", "authFailed": "true"]),
    Row("download: failed to start", ["error! failed to start downloading item 123456\n"], .itemSignedIn,
        ["failure": "final generic"]),
    Row("download: failed to start, unfinished", ["error! failed to start downloading item 123456"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Workshop files…"]),
    Row("assets: depot download failed", ["depot download failed\n"], .assets,
        ["failure": "final assets", "authFailed": "true"]),
    Row("assets: depot download failed, item run", ["depot download failed\n"], .item),
    Row("assets: depot download failed, unfinished", ["depot download failed"], .assets),
    Row("assets: error! app", ["error! app '431960' state is 0x202 after update job.\n"], .assets,
        ["failure": "final assets", "authFailed": "true"]),
    Row("assets: error! app, item run", ["error! app '431960' state is 0x202 after update job.\n"], .item,
        ["phase": "updating", "status": "Updating the private SteamCMD runtime…"]),
    Row("assets: error! app, unfinished", ["error! app '431960' state is 0x202 after update job."], .assets,
        ["phase": "updating", "status": "Updating the private SteamCMD runtime…"]),
    Row("assets: failed to install app", ["failed to install app '431960'\n"], .assetsSignedIn, ["failure": "final assets"]),
    Row("sign-in: invalid password", ["error: invalid password\n"], .item,
        ["failure": "final credentials", "authFailed": "true"]),
    Row("sign-in: unfinished", ["error: invalid password"], .item),
    Row("sign-in: invalid login", ["invalid login\n"], .item, ["failure": "final credentials", "authFailed": "true"]),
    Row("sign-in: account logon denied", ["account logon denied\n"], .item,
        ["failure": "final credentials", "authFailed": "true"]),
    Row("sign-in: the whole line decides the kind", ["account logon denied, need two-factor code\n"], .item,
        ["method": "authenticatorCode", "failure": "final steamGuard", "authFailed": "true"]),
    Row("failure before prompt: whole", ["invalid password. password:\n"], .item,
        ["failure": "final credentials", "authFailed": "true"]),
    Row("failure before prompt: unfinished", ["invalid password. password:"], .item,
        ["prompt": "password", "phase": "signingIn", "status": "Enter your Steam password below"]),

    // A saved sign-in Steam no longer takes.
    Row("saved sign-in rejected", ["warning (invalid cached credentials)\n"], .item,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected: unfinished", ["warning (invalid cached credentials)"], .item,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected: expired, signed in", ["cached credentials expired\n"], .itemSignedIn,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected: revoked", ["cached credential revoked\n"], .item,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected, then password", ["cached credentials invalid, password:"], .item,
        ["cached": "true", "phase": "signingIn", "prompt": "password", "status": "Enter your Steam password below"]),
    Row("saved sign-in rejected, ending in code:", ["cached credentials invalid, steam guard code:\n"], .item,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected while logging in", ["logging in using cached credentials... expired\n"], .item,
        ["cached": "true", "phase": "signingIn", "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),
    Row("saved sign-in rejected on a whole-line failure", ["error: invalid password; cached credentials invalid\n"],
        .item, ["cached": "true", "failure": "final cachedCredentials", "authFailed": "true"]),
    Row("saved sign-in rejected on a whole-line failure: unfinished", ["error: invalid password; cached credentials invalid"],
        .item, ["cached": "true", "phase": "signingIn",
                "status": "Saved Steam sign-in expired; waiting for fresh authentication…"]),

    // Prompts.
    Row("password: unfinished", ["password: "], .item,
        ["prompt": "password", "phase": "signingIn", "status": "Enter your Steam password below"]),
    Row("password: whole", ["password:\n"], .item,
        ["prompt": "password", "phase": "signingIn", "status": "Enter your Steam password below"]),
    Row("password: signed in", ["password: "], .itemSignedIn,
        ["prompt": "password", "phase": "signingIn", "status": "Enter your Steam password below"]),
    Row("password: two chunks", ["pass", "word: "], .item,
        ["prompt": "password", "phase": "signingIn", "status": "Enter your Steam password below"]),
    Row("code: unfinished", ["steam guard code: "], .item,
        ["prompt": "guardCode", "phase": "signingIn", "status": "Enter the code from Steam Guard or your email"]),
    Row("code: whole", ["steam guard code:\n"], .item,
        ["prompt": "guardCode", "phase": "signingIn", "status": "Enter the code from Steam Guard or your email"]),
    Row("code: signed in", ["steam guard code:\n"], .itemSignedIn,
        ["prompt": "guardCode", "phase": "signingIn", "status": "Enter the code from Steam Guard or your email"]),
    Row("code: two-factor, unfinished", ["two-factor code:"], .item,
        ["prompt": "guardCode", "guard": "authenticatorCode", "phase": "signingIn",
         "status": "Enter the code from Steam Guard or your email"]),
    Row("code: two-factor, whole", ["two-factor code:\n"], .item,
        ["method": "authenticatorCode", "prompt": "guardCode", "guard": "authenticatorCode", "phase": "signingIn",
         "status": "Enter the code from Steam Guard or your email"]),
    Row("code: after a line that named a method", ["a code was sent to your email address\n", "steam guard code:"], .item,
        ["method": "emailCode", "prompt": "guardCode", "guard": "emailCode", "phase": "signingIn",
         "status": "Enter the code from Steam Guard or your email"]),
    Row("code: method named on its own whole line", ["enter the code from your email, code:\n"], .item,
        ["method": "emailCode", "prompt": "guardCode", "guard": "emailCode", "phase": "signingIn",
         "status": "Enter the code from Steam Guard or your email"]),
    Row("code: method named on its own unfinished line", ["enter the code from your email, code:"], .item,
        ["prompt": "guardCode", "phase": "signingIn", "status": "Enter the code from Steam Guard or your email"]),
    Row("approval: whole", ["please confirm the login in the steam mobile app on your phone.\n"], .item,
        ["method": "authenticatorCode", "guard": "mobileApproval", "phase": "signingIn",
         "status": "Approve the sign-in in the Steam mobile app"]),
    Row("approval: unfinished", ["please confirm the login in the steam mobile app on your phone."], .item,
        ["guard": "mobileApproval", "phase": "signingIn", "status": "Approve the sign-in in the Steam mobile app"]),
    Row("approval: steam guard", ["confirm the sign-in with steam guard\n"], .item,
        ["guard": "mobileApproval", "phase": "signingIn", "status": "Approve the sign-in in the Steam mobile app"]),
    Row("approval: confirm alone", ["please confirm your email address\n"], .item, ["method": "emailCode"]),
    Row("code before approval", ["confirm in the steam mobile app or enter the code:\n"], .item,
        ["method": "authenticatorCode", "prompt": "guardCode", "guard": "authenticatorCode", "phase": "signingIn",
         "status": "Enter the code from Steam Guard or your email"]),

    // Progress and milestones.
    Row("item downloaded: whole", ["success. downloaded item 123456 to \"/tmp/x\" (1024 bytes)\n"], .item,
        ["itemDone": "true", "authenticating": "false", "accepted": "true", "phase": "finishing", "progress": "1.0",
         "status": "Download finished; waiting for SteamCMD to close…"]),
    Row("item downloaded: unfinished", ["success. downloaded item 123456 to \"/tmp/x\" (1024 bytes)"], .item,
        ["itemDone": "true", "authenticating": "false", "accepted": "true", "phase": "finishing", "progress": "1.0",
         "status": "Download finished; waiting for SteamCMD to close…"]),
    Row("item downloaded: assets run", ["success. downloaded item 123456\n"], .assetsSignedIn,
        ["itemDone": "true", "phase": "finishing", "progress": "1.0", "status": "Download finished; waiting for SteamCMD to close…"]),
    Row("downloaded before downloading", ["downloading item 123456 ... success. downloaded item 123456\n"], .itemSignedIn,
        ["itemDone": "true", "phase": "finishing", "progress": "1.0", "status": "Download finished; waiting for SteamCMD to close…"]),
    Row("depot complete: whole",
        ["Depot download complete : \"/Tmp/Run/steamapps/content/app_431960/depot_431961\" (241 files, 788 MB)\n"], .assets,
        ["depotDone": "true", "depotFolder": "/tmp/run/steamapps/content/app_431960/depot_431961", "authenticating": "false",
         "accepted": "true", "phase": "finishing", "progress": "1.0", "status": "Download finished; validating scene assets…"]),
    Row("depot complete: unfinished",
        ["depot download complete : \"/tmp/run/steamapps/content/app_431960/depot_431961\" (241 files, 788 mb)"], .assets),
    Row("depot complete: item run",
        ["depot download complete : \"/tmp/run/steamapps/content/app_431960/depot_431961\" (241 files, 788 mb)\n"], .item),
    Row("depot complete: no folder", ["depot download complete\n"], .assetsSignedIn,
        ["depotDone": "true", "phase": "finishing", "progress": "1.0", "status": "Download finished; validating scene assets…"]),
    Row("depot complete: indented", ["  depot download complete : \"/a b/c\"\n"], .assetsSignedIn,
        ["depotDone": "true", "depotFolder": "/a b/c", "phase": "finishing", "progress": "1.0",
         "status": "Download finished; validating scene assets…"]),
    Row("depot started: whole", ["downloading depot 431961 (788 mb) ...\n"], .assets,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Wallpaper Engine files…", "expected": "826277888"]),
    Row("depot started: unfinished", ["downloading depot 431961 (788 mb) ..."], .assets,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Wallpaper Engine files…", "expected": "826277888"]),
    Row("depot started: no size", ["downloading depot 431961 ...\n"], .assetsSignedIn,
        ["phase": "transferring", "network": "true", "status": "Downloading Wallpaper Engine files…"]),
    Row("depot started: item run", ["downloading depot 431961 (788 mb) ...\n"], .item),
    Row("item transfer: whole", ["downloading item 123456 ...\n"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Workshop files…"]),
    Row("item transfer: unfinished", ["downloading item 123456 ..."], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Workshop files…"]),
    Row("item transfer: assets run", ["downloading item 123456 ...\n"], .assetsSignedIn,
        ["phase": "transferring", "network": "true", "status": "Downloading Workshop files…"]),
    Row("signed in: whole", ["waiting for user info...ok\n"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "requesting",
         "status": "Signed in; requesting your Workshop download…"]),
    Row("signed in: unfinished", ["waiting for user info...ok"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "requesting",
         "status": "Signed in; requesting your Workshop download…"]),
    Row("signed in: logged in ok, assets", ["logged in ok\n"], .assets,
        ["authenticating": "false", "accepted": "true", "phase": "requesting",
         "status": "Signed in; requesting Wallpaper Engine’s shared assets…"]),
    Row("saved sign-in before logging in", ["logging in using cached credentials\n"], .item,
        ["phase": "signingIn", "status": "Using your saved Steam sign-in…"]),
    Row("saved sign-in: unfinished, signed in", ["logging in using cached credentials"], .itemSignedIn,
        ["phase": "signingIn", "status": "Using your saved Steam sign-in…"]),
    Row("logging in: whole", ["logging in user 'localtest' to steam public...\n"], .item,
        ["phase": "signingIn", "status": "Waiting for Steam authentication…"]),
    Row("logging in: unfinished", ["logging in user 'localtest' to steam public..."], .item,
        ["phase": "signingIn", "status": "Waiting for Steam authentication…"]),
    Row("logging in: signed in", ["logging in user 'localtest' to steam public...\n"], .itemSignedIn),
    Row("logging in: client config", ["waiting for client config...ok\n"], .item,
        ["phase": "signingIn", "status": "Waiting for Steam authentication…"]),
    Row("logging in: user info", ["waiting for user info...\n"], .item,
        ["phase": "signingIn", "status": "Waiting for Steam authentication…"]),
    Row("logging in before update: signed in", ["logging in to check for updates\n"], .itemSignedIn),
    Row("logging in before update: signing in", ["logging in to check for updates\n"], .item,
        ["phase": "signingIn", "status": "Waiting for Steam authentication…"]),
    Row("update: whole", ["checking for available updates...\n"], .item,
        ["phase": "updating", "status": "Updating the private SteamCMD runtime…"]),
    Row("update: unfinished", ["checking for available updates..."], .item,
        ["phase": "updating", "status": "Updating the private SteamCMD runtime…"]),
    Row("update: verifying installation", ["verifying installation...\n"], .item,
        ["phase": "updating", "status": "Updating the private SteamCMD runtime…"]),
    Row("update: signed in", ["checking for available updates...\n"], .itemSignedIn),
    Row("update last", ["update: downloading item 123456\n"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "network": "true",
         "status": "Downloading Workshop files…"]),

    // Sequences.
    Row("a line after a failure", ["failed (timeout)\n", "cached credentials invalid, password: "], .item,
        ["failure": "final connection", "authFailed": "true"]),
    Row("the same unfinished end judged twice", ["steam guard code: ", ""], .item,
        ["prompt": "guardCode", "phase": "signingIn", "status": "Enter the code from Steam Guard or your email"]),
    Row("an unfinished transfer line that fails once whole", ["error! failed to start downloading item 123456", "\n"], .item,
        ["authenticating": "false", "accepted": "true", "phase": "transferring", "status": "Downloading Workshop files…",
         "failure": "final generic"]),
    Row("a failure line cut before its reason", ["error! download item 123456 failed", " (timeout)\n"], .itemSignedIn,
        ["failure": "transient dropped"]),
  ]

  /// The statuses the ladder writes, by the English key the catalog knows them under, so the table
  /// reads the same in whatever language the test host runs.
  private let statusKeys: [String: String] = Dictionary(
    [
      "Preparing a private SteamCMD download…", "Saved Steam sign-in expired; waiting for fresh authentication…",
      "Enter your Steam password below", "Enter the code from Steam Guard or your email",
      "Approve the sign-in in the Steam mobile app", "Download finished; waiting for SteamCMD to close…",
      "Download finished; validating scene assets…", "Downloading Wallpaper Engine files…", "Downloading Workshop files…",
      "Signed in; requesting Wallpaper Engine’s shared assets…", "Signed in; requesting your Workshop download…",
      "Using your saved Steam sign-in…", "Waiting for Steam authentication…", "Updating the private SteamCMD runtime…",
    ].map { (String(localized: String.LocalizationValue($0)), $0) }, uniquingKeysWith: { first, _ in first })

  /// The messages a failure can carry, by a short name.
  private let messageNames: [String: String] = {
    var names = [
      String(localized: "Steam ended this session because the account signed in somewhere else. Retry once the other sign-in is done."): "conflict",
      String(localized: "Steam denied this download. Sign in with an account that owns Wallpaper Engine and has access to this Workshop item."): "denied",
      String(localized: "Steam could not download this wallpaper. Downloads require a Steam account that has purchased Wallpaper Engine. Buy it on Steam or sign in with an account that already owns it, then retry. If this account already owns it, the wallpaper may be private or removed; check its Workshop page."): "generic",
      String(localized: "Steam could not install Wallpaper Engine’s shared assets. Confirm ownership and check available disk space, then retry."): "assets",
      String(localized: "The connection to Steam dropped while downloading. Check your connection and try again; what was already downloaded is kept."): "dropped",
    ]
    let kinds: [SteamCMDReportedFailure] = [.cachedCredentials, .steamGuard, .connection, .rateLimited, .credentials, .unknown]
    for kind in kinds { names[kind.message] = "\(kind)" }
    return names
  }()

  func testEachLineChangesTheRunAsTheLadderDecides() {
    for row in rows {
      let before = state(after: [], in: row.run)
      let after = state(after: row.chunks, in: row.run)
      XCTAssertEqual(after.filter { before[$0.key] != $0.value }, row.changes, row.name)
    }
  }

  private func state(after chunks: [String], in run: Run) -> [String: String] {
    let downloader = WorkshopDownloader(
      sessionDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mwe-output-\(UUID().uuidString)"),
      networkMonitor: FixtureNetworkMonitor())
    var facts = downloader.consumeOutputForTesting(chunks, kind: run.kind, authenticating: run.authenticating)
    let message = facts.removeValue(forKey: "failureMessage") ?? "-"
    if let failure = facts["failure"], failure != "-" { facts["failure"] = "\(failure) \(messageNames[message] ?? message)" }
    facts["phase"] = downloader.phase.rawValue
    facts["prompt"] = downloader.prompt.map { "\($0)" } ?? "-"
    facts["guard"] = downloader.steamGuardChallenge.map { "\($0)" } ?? "-"
    facts["status"] = statusKeys[downloader.status] ?? downloader.status
    facts["progress"] = downloader.progress.map { "\($0)" } ?? "-"
    facts["conflict"] = "\(downloader.endedBySessionConflict)"
    facts["rateLimit"] = "\(downloader.endedByRateLimit)"
    facts["authenticating"] = "\(downloader.isAuthenticating)"
    return facts
  }
}
