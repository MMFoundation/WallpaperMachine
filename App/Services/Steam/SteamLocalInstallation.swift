import Darwin
import Foundation

/// A signed-in Steam account found in the Mac's own Steam client installation.
struct SteamLocalAccount: Equatable, Sendable {
    let steamID: String
    let accountName: String
    let personaName: String?
    let hasCachedCredentials: Bool
}

/// Reads the Mac's local Steam client configuration (`~/Library/Application Support/Steam`) without
/// touching any keychain item or running Steam, so an already signed-in Mac need not ask for the
/// account again. Symlinks and oversized files are refused.
enum SteamLocalInstallation {
    static let ignoredAccountKey = "WallpaperMachine.ignoredLocalSteamAccount"
    static let autoImportDisabledKey = "WallpaperMachine.localSteamAutoImportDisabled"
    private static let maximumLoginUsersBytes = 1_048_576
    private static let maximumConfigBytes = 4_194_304

    private struct RankedAccount {
        let account: SteamLocalAccount
        let preferred: Bool
        let timestamp: Int64
    }

    static func detect(at steamDirectory: URL?) -> SteamLocalAccount? {
        guard let steamDirectory, let entries = loginUserEntries(in: steamDirectory) else { return nil }
        let cached = hasCachedCredentials(at: steamDirectory)
        var best: RankedAccount?
        for (steamID, details) in entries {
            guard let candidate = eligibleAccount(
                steamID: steamID, details: details, hasCachedCredentials: cached)
            else { continue }
            best = preferredAccount(candidate, over: best)
        }
        return best?.account
    }

    static func isAutoImportDisabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: autoImportDisabledKey)
    }

    static func disableAutoImport(in defaults: UserDefaults) {
        defaults.set(true, forKey: autoImportDisabledKey)
    }

    static func enableAutoImport(in defaults: UserDefaults) {
        defaults.removeObject(forKey: autoImportDisabledKey)
    }

    static func isIgnored(_ accountName: String, in defaults: UserDefaults) -> Bool {
        guard let ignored = defaults.string(forKey: ignoredAccountKey).flatMap(WorkshopDownloader.normalizedAccount),
              let normalized = WorkshopDownloader.normalizedAccount(accountName)
        else { return false }
        return ignored == normalized
    }

    static func ignore(_ accountName: String?, in defaults: UserDefaults) {
        if let normalized = accountName.flatMap(WorkshopDownloader.normalizedAccount) {
            defaults.set(normalized, forKey: ignoredAccountKey)
        }
    }

    static func clearIgnoredIfMatching(_ accountName: String, in defaults: UserDefaults) {
        if isIgnored(accountName, in: defaults) {
            defaults.removeObject(forKey: ignoredAccountKey)
        }
    }

    private static func loginUserEntries(in steamDirectory: URL) -> [(key: String, value: SteamKeyValues)]? {
        guard isRegularDirectory(steamDirectory) else { return nil }
        let configDirectory = steamDirectory.appendingPathComponent("config", isDirectory: true)
        guard isRegularDirectory(configDirectory) else { return nil }
        let loginUsersFile = configDirectory.appendingPathComponent("loginusers.vdf")
        guard let text = readRegularText(at: loginUsersFile, maximumBytes: maximumLoginUsersBytes),
              let parsed = try? SteamKeyValues.parse(text),
              case .block(let entries) = parsed["users"]
        else { return nil }
        return entries
    }

    private static func eligibleAccount(
        steamID: String, details: SteamKeyValues, hasCachedCredentials: Bool
    ) -> RankedAccount? {
        guard SteamWebSession.isSteamID(steamID),
              details["RememberPassword"]?.string == "1",
              details["WantsOfflineMode"]?.string != "1",
              let rawName = details["AccountName"]?.string,
              let accountName = WorkshopDownloader.normalizedAccount(rawName)
        else { return nil }
        let preferred = details["MostRecent"]?.string == "1" || details["AutoLogin"]?.string == "1"
        let timestamp = details["timestamp"]?.string.flatMap(Int64.init) ?? 0
        let persona = SteamWebSession.normalizedPersonaName(details["PersonaName"]?.string)
        let account = SteamLocalAccount(
            steamID: steamID, accountName: accountName, personaName: persona,
            hasCachedCredentials: hasCachedCredentials)
        return RankedAccount(account: account, preferred: preferred, timestamp: timestamp)
    }

    private static func preferredAccount(_ candidate: RankedAccount, over current: RankedAccount?) -> RankedAccount {
        guard let current else { return candidate }
        if candidate.preferred != current.preferred {
            return candidate.preferred ? candidate : current
        }
        return candidate.timestamp > current.timestamp ? candidate : current
    }

    private static func hasCachedCredentials(at steamDirectory: URL) -> Bool {
        let localVDF = steamDirectory.appendingPathComponent("local.vdf")
        let configVDF = steamDirectory.appendingPathComponent("config/config.vdf")
        return hasConnectCache(at: localVDF) || hasConnectCache(at: configVDF) || hasSentryFile(in: steamDirectory)
    }

    private static func hasConnectCache(at file: URL) -> Bool {
        guard let text = readRegularText(at: file, maximumBytes: maximumConfigBytes),
              let parsed = try? SteamKeyValues.parse(text)
        else { return false }
        for root in ["MachineUserConfigStore", "InstallConfigStore"] {
            if case .block(let entries) = parsed[root]?["Software"]?["Valve"]?["Steam"]?["ConnectCache"],
               entries.contains(where: { !($0.value.string ?? "").isEmpty }) {
                return true
            }
        }
        return false
    }

    private static func hasSentryFile(in steamDirectory: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: steamDirectory.path) else { return false }
        return names.contains { name in
            guard name.hasPrefix("ssfn") else { return false }
            let file = steamDirectory.appendingPathComponent(name)
            var info = stat()
            return lstat(file.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size > 0
        }
    }

    private static func isRegularDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func readRegularText(at url: URL, maximumBytes: Int) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= Int64(maximumBytes),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
