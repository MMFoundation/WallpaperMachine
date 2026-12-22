import Darwin
import XCTest

@testable import WallpaperMachine

/// Local macOS Steam client detection (`~/Library/Application Support/Steam`) and automatic
/// bootstrap of `SteamSession` without touching the source folder's permissions or re-importing
/// after an explicit log-out.
@MainActor
final class SteamLocalInstallationTests: XCTestCase {
    private static let steamID = "76561198000000001"
    private static let secondSteamID = "76561198000000002"

    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mwe-local-steam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func writeLocalSteam(
        in root: URL,
        loginUsers: String,
        localVDF: String? = nil,
        configVDF: String? = nil
    ) throws -> URL {
        let steam = root.appendingPathComponent("LocalSteam", isDirectory: true)
        let config = steam.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(
            at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: steam.path)
        try Data(loginUsers.utf8).write(to: config.appendingPathComponent("loginusers.vdf"))
        if let localVDF {
            try Data(localVDF.utf8).write(to: steam.appendingPathComponent("local.vdf"))
        }
        if let configVDF {
            try Data(configVDF.utf8).write(to: config.appendingPathComponent("config.vdf"))
        }
        return steam
    }

    func testDetectsPreferredAutoLoginAccountAndRootLocalVDFConnectCache() throws {
        let root = try makeTemporaryRoot()
        let steam = try writeLocalSteam(
            in: root,
            loginUsers: """
            "users"
            {
                "\(Self.secondSteamID)"
                {
                    "AccountName" "older_user"
                    "PersonaName" "Older"
                    "RememberPassword" "1"
                    "AutoLogin" "0"
                    "timestamp" "1900000000"
                }
                "\(Self.steamID)"
                {
                    "AccountName" "Active_User"
                    "PersonaName" "  Pixel Cat  "
                    "RememberPassword" "1"
                    "WantsOfflineMode" "0"
                    "AutoLogin" "1"
                    "timestamp" "1800000000"
                }
            }
            """,
            localVDF: """
            "MachineUserConfigStore"
            {
                "Software"
                {
                    "Valve"
                    {
                        "Steam"
                        {
                            "ConnectCache"
                            {
                                "c7aaf6631" "deadbeef0123456789"
                            }
                        }
                    }
                }
            }
            """)

        let detected = try XCTUnwrap(SteamLocalInstallation.detect(at: steam))
        XCTAssertEqual(detected.steamID, Self.steamID)
        XCTAssertEqual(detected.accountName, "active_user")
        XCTAssertEqual(detected.personaName, "Pixel Cat")
        XCTAssertTrue(detected.hasCachedCredentials)
    }

    func testSkipsOfflineAndUnrememberedAccountsAndRefusesSymlinks() throws {
        let root = try makeTemporaryRoot()
        let ineligible = try writeLocalSteam(
            in: root,
            loginUsers: """
            "users"
            {
                "\(Self.steamID)"
                {
                    "AccountName" "offline_user"
                    "RememberPassword" "1"
                    "WantsOfflineMode" "1"
                    "AutoLogin" "1"
                }
                "\(Self.secondSteamID)"
                {
                    "AccountName" "forgotten_user"
                    "RememberPassword" "0"
                    "AutoLogin" "1"
                }
            }
            """)
        XCTAssertNil(SteamLocalInstallation.detect(at: ineligible))

        let eligibleRoot = try makeTemporaryRoot()
        let eligible = try writeLocalSteam(
            in: eligibleRoot,
            loginUsers: """
            "users"
            {
                "\(Self.steamID)"
                {
                    "AccountName" "valid_user"
                    "RememberPassword" "1"
                    "AutoLogin" "1"
                }
            }
            """)
        XCTAssertNotNil(SteamLocalInstallation.detect(at: eligible))

        let linked = root.appendingPathComponent("LinkedSteam")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: eligible)
        XCTAssertNil(SteamLocalInstallation.detect(at: linked))
    }

    func testExplicitLogOutOfDifferentAccountStillDisablesLocalAutoImport() throws {
        let root = try makeTemporaryRoot()
        let (defaults, _) = try TemporaryDefaults.make(for: self)
        let steam = try writeLocalSteam(
            in: root,
            loginUsers: """
            "users"
            {
                "\(Self.steamID)"
                {
                    "AccountName" "localplayer"
                    "PersonaName" "Local Player"
                    "RememberPassword" "1"
                    "AutoLogin" "1"
                }
            }
            """,
            localVDF: """
            "MachineUserConfigStore"
            {
                "Software" { "Valve" { "Steam" { "ConnectCache" { "abc1" "0123456789abcdef" } } } }
            }
            """)

        // Verify the fixture is importable when fresh defaults have no prior explicit logout.
        let (freshDefaults, _) = try TemporaryDefaults.make(for: self)
        let freshProbe = WorkshopDownloadManager(
            sessionDirectory: root.appendingPathComponent("Support/FreshProbe", isDirectory: true),
            localSteamDirectory: steam, defaults: freshDefaults)
        XCTAssertEqual(freshProbe.savedAccount, "localplayer")

        let sessionDir = root.appendingPathComponent("Support/SteamSession", isDirectory: true)
        let existingConfig = sessionDir.appendingPathComponent(
            "Library/Application Support/Steam/config", isDirectory: true)
        try FileManager.default.createDirectory(at: existingConfig, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: existingConfig.appendingPathComponent("config.vdf"))
        try Data("otherplayer".utf8).write(to: sessionDir.appendingPathComponent("account"))

        let manager = WorkshopDownloadManager(
            sessionDirectory: sessionDir, localSteamDirectory: steam, defaults: defaults)
        XCTAssertEqual(manager.savedAccount, "otherplayer")

        manager.forgetSavedAccount()
        XCTAssertNil(manager.savedAccount)

        let relaunched = WorkshopDownloadManager(
            sessionDirectory: sessionDir, localSteamDirectory: steam, defaults: defaults)
        XCTAssertNil(relaunched.savedAccount)
    }

    func testDownloadManagerImportsLocalSteamSessionWithoutMutatingSourceAndHonorsExplicitLogOut() throws {
        let root = try makeTemporaryRoot()
        let (defaults, _) = try TemporaryDefaults.make(for: self)
        let steam = try writeLocalSteam(
            in: root,
            loginUsers: """
            "users"
            {
                "\(Self.steamID)"
                {
                    "AccountName" "LocalPlayer"
                    "PersonaName" "Local Player"
                    "RememberPassword" "1"
                    "AutoLogin" "1"
                    "timestamp" "1800000000"
                }
            }
            """,
            localVDF: """
            "MachineUserConfigStore"
            {
                "Software" { "Valve" { "Steam" { "ConnectCache" { "abc1" "0123456789abcdef" } } } }
            }
            """,
            configVDF: """
            "InstallConfigStore"
            {
                "Software" { "Valve" { "Steam" { "Accounts" { "localplayer" { "SteamID" "\(Self.steamID)" } } } } }
            }
            """)
        try Data("registry:localplayer".utf8).write(to: steam.appendingPathComponent("registry.vdf"))

        let sessionDir = root.appendingPathComponent("Support/SteamSession", isDirectory: true)
        let manager = WorkshopDownloadManager(
            sessionDirectory: sessionDir, localSteamDirectory: steam, defaults: defaults)
        XCTAssertEqual(manager.savedAccount, "localplayer")

        // Source folder permissions stay 0755; imported private cache gets 0700 / 0600 and root local.vdf.
        let sourcePerms = (try FileManager.default.attributesOfItem(atPath: steam.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(sourcePerms, 0o755)
        let importedLocalVDF = sessionDir.appendingPathComponent("Library/Application Support/Steam/local.vdf")
        let importedConfigVDF = sessionDir.appendingPathComponent("Library/Application Support/Steam/config/config.vdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedLocalVDF.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedConfigVDF.path))
        let importedPerms = (try FileManager.default.attributesOfItem(atPath: importedLocalVDF.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(importedPerms, 0o600)

        // Logging out removes the private cache and prevents silent re-import on the next launch.
        manager.forgetSavedAccount()
        XCTAssertNil(manager.savedAccount)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path))

        let relaunched = WorkshopDownloadManager(
            sessionDirectory: sessionDir, localSteamDirectory: steam, defaults: defaults)
        XCTAssertNil(relaunched.savedAccount)
    }
}
