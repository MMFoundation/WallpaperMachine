import Foundation

struct FocusWallpaperSelection: Codable, Equatable, Sendable {
    let target: WallpaperAutomationTarget
    let displayID: String?

    var key: String {
        // Length-delimited fields do not alias ids containing punctuation.
        [target.kind.rawValue, target.id, displayID ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
    }
}

struct WallpaperAutomationDisplayState: Codable, Equatable, Sendable {
    var playlist: DisplayPlaylist
    var wallpaperID: String?
    /// Earlier journals omitted this field. A display emptied by the user has a different
    /// hold that ends when a wallpaper appears and must not be revived on restoration.
    var wasUserPaused: Bool?
}

struct FocusWallpaperRestore: Codable, Equatable, Sendable {
    var key: String
    var before: WallpaperAutomationDisplayState
    var expectedPlaylist: DisplayPlaylist
    var preserveWallpaper = false
    var baselineKey: String?
    var pending = false
    var expectedUserPause: Bool?
    /// A nested override can displace a manual wallpaper. Keep its identity even
    /// when returning to it requires an actual switch instead of leaving it alone.
    var manualBaseline: Bool?
    /// A failed or superseded first override left the original playlist running.
    /// Its recovery record protects the choice without restarting that playlist.
    var baselineStillActive: Bool?

    /// An explicit pause or resume is a newer user decision even if the plan's fields
    /// are unchanged. An interrupted assignment has no confirmed result to compare yet.
    func owns(_ current: WallpaperAutomationDisplayState) -> Bool {
        pending || (current.playlist == expectedPlaylist && (current.wasUserPaused == true) == (expectedUserPause == true))
    }
}

/// Temporary wallpaper override tiers above base automatic selection, in descending priority.
enum WallpaperAutomationOverrideKind: String, Codable, Equatable, Sendable {
    case focus
    case app
    case battery
}

/// What the scheduler decided during its existing evaluation. A schedule can have a next
/// occurrence while a pinned desktop or a temporary choice masks it on this display.
struct WallpaperSelectionStatus: Equatable, Sendable {
    enum Pending: Equatable, Sendable {
        case change, restoration
    }
    var desktopPinned = false
    var waitingForDesktop = false
    var playbackPaused = false
    var pending: Pending?
}

/// Persistent rules and local override recovery; runtime status is separate from settings.
@MainActor
final class WallpaperAutomationStore {
    static let shared = WallpaperAutomationStore()
    /// Reserved display key for settings that apply across all enabled independent displays (such
    /// as the global battery wallpaper override), stored inside `configurationsKey` so existing
    /// backup/restore validation covers it without extra UserDefaults keys.
    nonisolated static let globalDisplayID = "*"
    nonisolated static let configurationsKey = "WallpaperMachine.automaticWallpapers"
    nonisolated static let locationKey = "WallpaperMachine.solarLocation"
    nonisolated static let solarKey = "WallpaperMachine.solarSettings"
    nonisolated static let handledKey = "WallpaperMachine.automaticWallpaperHandled"
    nonisolated static let manualSelectionsKey = "WallpaperMachine.automaticWallpaperManualSelections"
    nonisolated static let failuresKey = "WallpaperMachine.automaticWallpaperFailures"
    nonisolated static let focusRestoreKey = "WallpaperMachine.focusWallpaperRestore"
    static let didChangeNotification = Notification.Name("WallpaperMachine.automationSettingsChanged")
    static let statusChangedNotification = Notification.Name("WallpaperMachine.automationStatusChanged")
    private let defaults: UserDefaults
    private(set) var configurations: [String: DisplayWallpaperAutomation]
    private(set) var solar: WallpaperSolarSettings
    /// The coordinates the sunset and sunrise rules plan with, whatever their source.
    var location: WallpaperSolarLocation? { solar.location }
    private(set) var handled: [String: String]
    private(set) var focusRestore: [String: FocusWallpaperRestore]
    /// Displays whose saved rules, or Focus recovery record, this build could not read (a newer
    /// build's, or damaged), as they were saved. Every save writes them back unchanged, so
    /// editing one display never erases another's; giving such a display new rules replaces it.
    private var unreadConfigurations: [String: Data] = [:]
    private var unreadFocusRestore: [String: Data] = [:]
    private(set) var loadError: String?
    private(set) var errors: [String: String] = [:]
    /// The scheduler rechecks a Retry at the moment it is pressed, even if the new rule's
    /// notification or the regular timer has not caught up with the clock yet.
    var retryIsCurrent: (@MainActor (_ display: String, _ key: String) -> Bool)?
    private(set) var next: [String: WallpaperAutomationOccurrence] = [:]
    private(set) var focusedDisplays: Set<String> = []
    private(set) var activeOverrides: [String: WallpaperAutomationOverrideKind] = [:]
    private(set) var selectionStatus: [String: WallpaperSelectionStatus] = [:]
    private(set) var manualSelections: Set<String> = []
    var manualChoice: (@MainActor (String) -> Void)?

    init(defaults: UserDefaults = ClientPreferences.defaults) {
        self.defaults = defaults
        var failed = false
        func read<T: Decodable>(_ key: String, _ type: T.Type, fallback: T) -> T {
            guard let data = defaults.data(forKey: key) else { return fallback }
            guard data.count <= 2 * 1024 * 1024, let value = try? JSONDecoder().decode(type, from: data) else {
                failed = true
                return fallback
            }
            return value
        }
        // One display's record this build cannot read must not take the other displays' with it.
        func readKeyed<T: Decodable>(_ key: String, _ type: T.Type, accepts: (String, T) -> Bool)
            -> (values: [String: T], unread: [String: Data]) {
            guard let data = defaults.data(forKey: key) else { return ([:], [:]) }
            guard data.count <= 2 * 1024 * 1024,
                  let stored = PreservedJSON.readObject(data, as: type, accepts: accepts),
                  stored.values.count + stored.unread.count <= Self.displayLimit else {
                failed = true
                return ([:], [:])
            }
            if !stored.unread.isEmpty { failed = true }
            return stored
        }
        let stored = readKeyed(Self.configurationsKey, DisplayWallpaperAutomation.self) {
            Self.validDisplay($0) && $1.isValid
        }
        configurations = stored.values
        unreadConfigurations = stored.unread
        if let data = defaults.data(forKey: Self.solarKey),
           let stored = try? JSONDecoder().decode(WallpaperSolarSettings.self, from: data),
           stored.isValid {
            solar = stored
        } else {
            if defaults.data(forKey: Self.solarKey) != nil { failed = true }
            // Settings written before the source existed hold a bare location; read it as the
            // coordinates source so an upgrade keeps the user's position. Only the fallback
            // reads it: a corrupt legacy value must not fail a working settings record.
            let legacyLocation: WallpaperSolarLocation? = defaults.data(forKey: Self.locationKey).flatMap {
                guard let value = try? JSONDecoder().decode(WallpaperSolarLocation.self, from: $0),
                      value.isValid else { failed = true; return nil }
                return value
            }
            solar = WallpaperSolarSettings(location: legacyLocation)
        }
        handled = read(Self.handledKey, [String: String].self, fallback: [:])
            .filter { Self.validDisplay($0.key) && $0.value.count <= 4096 }
        let restores = readKeyed(Self.focusRestoreKey, FocusWallpaperRestore.self) {
            Self.validDisplay($0) && $1.key.count <= 4096
        }
        focusRestore = restores.values
        unreadFocusRestore = restores.unread
        // Persist only the event identity. Renderer error text may include a local path,
        // can be arbitrarily long and may be in the previous session's language.
        let failures = read(Self.failuresKey, [String: String].self, fallback: [:])
        for (display, key) in failures.prefix(Self.displayLimit) where handled[display] == key {
            errors[display] = String(localized: "The last automatic wallpaper change failed.")
        }
        let manual = read(Self.manualSelectionsKey, [String: String].self, fallback: [:])
        for (display, key) in manual.prefix(Self.displayLimit) where handled[display] == key && errors[display] == nil {
            manualSelections.insert(display)
        }
        if manualSelections.count != manual.count { persistManualSelections() }
        if failed {
            loadError = String(localized: "Some automatic wallpaper settings could not be read. Check your rules and Focus choices before using them.")
            AppLog.warn("automatic wallpaper preferences could not be fully decoded")
        }
    }

    func configuration(for display: String) -> DisplayWallpaperAutomation { configurations[display] ?? .init() }

    /// Optional battery wallpaper override shared across all enabled independent displays unless a
    /// display defines its own `batteryTarget`.
    var globalBatteryTarget: WallpaperAutomationTarget? {
        configurations[Self.globalDisplayID]?.batteryTarget
    }

    /// The battery wallpaper override that applies to `display`: its per-display choice if set,
    /// otherwise the global battery choice.
    func effectiveBatteryTarget(for display: String) -> WallpaperAutomationTarget? {
        guard display != Self.globalDisplayID else { return globalBatteryTarget }
        return configurations[display]?.batteryTarget ?? globalBatteryTarget
    }

    /// Sets or clears the global battery wallpaper override shared by all displays without their
    /// own per-display battery override.
    func setGlobalBatteryTarget(_ target: WallpaperAutomationTarget?) throws {
        guard target?.isValid != false else { throw Self.invalid() }
        guard globalBatteryTarget != target else { return }
        let held = configurations.count + unreadConfigurations.count
        guard configurations[Self.globalDisplayID] != nil || unreadConfigurations[Self.globalDisplayID] != nil
            || held < Self.displayLimit else { throw Self.invalid() }
        var updated = configurations
        if let target {
            var value = configurations[Self.globalDisplayID] ?? .init()
            value.mode = .off
            value.spacesEnabled = false
            value.batteryTarget = target
            value.revision = value.revision &+ 1
            updated[Self.globalDisplayID] = value
        } else {
            updated[Self.globalDisplayID] = nil
        }
        let data = try PreservedJSON.writeObject(updated, keeping: unreadConfigurations)
        configurations = updated
        unreadConfigurations[Self.globalDisplayID] = nil
        defaults.set(data, forKey: Self.configurationsKey)
        if unreadConfigurations.isEmpty && unreadFocusRestore.isEmpty { loadError = nil }
        changed()
    }

    func update(_ display: String, _ change: (inout DisplayWallpaperAutomation) throws -> Void) throws {
        // A display whose record could not be read still holds one of the places.
        let held = configurations.count + unreadConfigurations.count
        guard Self.validDisplay(display),
              configurations[display] != nil || unreadConfigurations[display] != nil || held < Self.displayLimit
        else { throw Self.invalid() }
        let before = configuration(for: display)
        var value = before
        try change(&value)
        guard value.isValid else { throw Self.invalid() }
        guard value != before else { return }
        value.revision = before.revision &+ 1
        var updated = configurations
        updated[display] = value
        let data = try PreservedJSON.writeObject(updated, keeping: unreadConfigurations)
        configurations = updated
        // The display has rules this build wrote now; what it could not read there is replaced.
        unreadConfigurations[display] = nil
        defaults.set(data, forKey: Self.configurationsKey)
        // The warning stands while a display's rules are still set aside unread.
        if unreadConfigurations.isEmpty && unreadFocusRestore.isEmpty { loadError = nil }
        changed()
    }

    func saveRule(_ rule: WallpaperAutomationRule, on display: String) throws {
        guard rule.isValid else { throw Self.invalid() }
        try update(display) { value in
            if let index = value.rules.firstIndex(where: { $0.id == rule.id }) { value.rules[index] = rule }
            else { value.rules.append(rule) }
        }
    }

    func removeRule(_ id: String, from display: String) throws {
        try update(display) { $0.rules.removeAll { $0.id == id } }
    }

    func setRuleEnabled(_ id: String, isEnabled: Bool, on display: String) throws {
        try update(display) { value in
            guard let index = value.rules.firstIndex(where: { $0.id == id }) else { throw Self.invalid() }
            value.rules[index].isEnabled = isEnabled
        }
    }

    /// Moves a saved rule one position up (-1) or down (+1). Moving past either end is a no-op.
    func moveRule(_ id: String, by direction: Int, on display: String) throws {
        guard direction == -1 || direction == 1 else { throw Self.invalid() }
        try update(display) { value in
            guard let index = value.rules.firstIndex(where: { $0.id == id }) else { throw Self.invalid() }
            let destination = index + direction
            guard value.rules.indices.contains(destination) else { return }
            value.rules.swapAt(index, destination)
        }
    }

    /// Reorders a display's saved rules to match `ids`. If `expected` is provided and does not match
    /// the current order, the reorder is rejected so a stale drag never overwrites a newer edit.
    func reorderRules(_ ids: [String], expected: [String]? = nil, on display: String) throws {
        try update(display) { value in
            let current = value.rules.map(\.id)
            if let expected, expected != current { throw Self.invalid() }
            guard ids.count == current.count, Set(ids) == Set(current) else { throw Self.invalid() }
            let byID = Dictionary(uniqueKeysWithValues: value.rules.map { ($0.id, $0) })
            value.rules = ids.compactMap { byID[$0] }
        }
    }

    func setLocation(_ value: WallpaperSolarLocation?) throws {
        guard value?.isValid != false else { throw Self.invalid() }
        guard solar.location != value else { return }
        var updated = solar
        updated.location = value
        try setSolar(updated)
    }

    func setSolar(_ value: WallpaperSolarSettings) throws {
        guard value.isValid else { throw Self.invalid() }
        guard solar != value else { return }
        defaults.set(try JSONEncoder().encode(value), forKey: Self.solarKey)
        // Keep the pre-source key in step so backups and older builds still find a location.
        if let location = value.location {
            defaults.set(try JSONEncoder().encode(location), forKey: Self.locationKey)
        } else {
            defaults.removeObject(forKey: Self.locationKey)
        }
        solar = value
        changed()
    }

    func retryKey(for display: String) -> String? {
        errors[display] == nil ? nil : handled[display]
    }

    @discardableResult
    func retry(_ display: String, expectedKey: String? = nil) -> Bool {
        if let key = expectedKey ?? retryKey(for: display) {
            guard retryKey(for: display) == key, retryIsCurrent?(display, key) != false else { return false }
        }
        handled[display] = nil
        errors[display] = nil
        if manualSelections.remove(display) != nil { persistManualSelections() }
        persistHandled()
        persistFailures()
        changed()
        return true
    }

    /// A rule was removed or superseded, or a temporary override ended. Retiring only the
    /// failed occurrence leaves successful and manual choices untouched.
    func retireFailure(on display: String, unless key: String?) {
        guard let failed = retryKey(for: display), failed != key else { return }
        errors[display] = nil
        handled[display] = nil
        persistFailures()
        persistHandled()
        statusChanged()
    }

    /// Returning to a configured appearance after an unconfigured one is a new
    /// occurrence, even though the planner uses the same key for both visits.
    func retireChoice(on display: String) {
        guard handled[display] != nil, errors[display] == nil else { return }
        handled[display] = nil
        if manualSelections.remove(display) != nil { persistManualSelections() }
        persistHandled()
        statusChanged()
    }

    func markHandled(_ key: String, on display: String, error: String? = nil, manual: Bool = false) {
        let wasFailed = errors[display] != nil
        handled[display] = key
        errors[display] = error
        if manual {
            manualSelections.insert(display)
            persistManualSelections()
        } else if manualSelections.remove(display) != nil {
            persistManualSelections()
        }
        selectionStatus[display]?.pending = nil
        if wasFailed || error != nil { persistFailures() }
        persistHandled()
        statusChanged()
    }

    func setStatus(
        on display: String, next: WallpaperAutomationOccurrence?, focused: Bool,
        activeOverride: WallpaperAutomationOverrideKind? = nil, selection: WallpaperSelectionStatus = .init()
    ) {
        let effectiveOverride = activeOverride ?? (focused ? .focus : nil)
        let state = selection == WallpaperSelectionStatus() ? nil : selection
        let changed = self.next[display] != next || self.selectionStatus[display] != state
            || focusedDisplays.contains(display) != focused
            || activeOverrides[display] != effectiveOverride
        self.next[display] = next
        if focused { focusedDisplays.insert(display) } else { focusedDisplays.remove(display) }
        activeOverrides[display] = effectiveOverride
        selectionStatus[display] = state
        if changed { statusChanged() }
    }

    func rememberFocus(_ record: FocusWallpaperRestore, on display: String) throws {
        var updated = focusRestore
        updated[display] = record
        let data = try PreservedJSON.writeObject(updated, keeping: unreadFocusRestore)
        focusRestore = updated
        unreadFocusRestore[display] = nil
        defaults.set(data, forKey: Self.focusRestoreKey)
        statusChanged()
    }

    /// A temporary change is in place and left the display with `playlist`. It starts from the saved
    /// record, which a playlist edited or deleted while the change was made has updated.
    func finishFocusChange(on display: String, expecting playlist: DisplayPlaylist, userPaused: Bool? = nil) throws {
        guard var record = focusRestore[display] else { return }
        record.expectedPlaylist = playlist
        record.expectedUserPause = userPaused
        record.pending = false
        try rememberFocus(record, on: display)
    }

    /// A temporary rule can select the very plan it interrupted. Pause and Resume then apply
    /// to both copies, without turning the temporary wallpaper into a manual assignment.
    func updateTemporaryPlanPause(on display: String, playlist: DisplayPlaylist, paused: Bool) throws {
        guard var record = focusRestore[display], !record.pending, record.expectedPlaylist == playlist,
              record.before.playlist == playlist else { return }
        record.before.wasUserPaused = paused ? true : nil
        record.expectedUserPause = record.before.wasUserPaused
        try rememberFocus(record, on: display)
    }

    func forgetFocus(on display: String) throws {
        guard focusRestore[display] != nil else { return }
        var updated = focusRestore
        updated[display] = nil
        let data = try PreservedJSON.writeObject(updated, keeping: unreadFocusRestore)
        focusRestore = updated
        defaults.set(data, forKey: Self.focusRestoreKey)
        statusChanged()
    }

    func preserveManualWallpaper(on display: String, baselineKey: String?, current: WallpaperAutomationDisplayState) {
        guard var record = focusRestore[display] else { return }
        if !record.owns(current) {
            // Choosing a different playlist replaces the old baseline too. A
            // nested override must return to the newly chosen playlist.
            record.before = current
            record.expectedPlaylist = current.playlist
            record.expectedUserPause = current.wasUserPaused
            record.baselineStillActive = true
        } else if record.preserveWallpaper, record.baselineKey == baselineKey, record.manualBaseline == true {
            return
        }
        record.preserveWallpaper = true
        record.manualBaseline = true
        record.baselineKey = baselineKey
        do { try rememberFocus(record, on: display) }
        catch { AppLog.error("could not save manual Focus wallpaper choice: \(error.localizedDescription)") }
    }

    /// An appearance key can recur while a temporary override covers the display.
    /// Once its period ends, only a fresh manual choice can claim the next one.
    func retireCoveredChoice(on display: String, unless baseKey: String?) {
        guard var record = focusRestore[display], let original = record.baselineKey, original != baseKey,
              record.manualBaseline == true || record.preserveWallpaper || record.before.wasUserPaused == true
        else { return }
        record.baselineKey = nil
        do { try rememberFocus(record, on: display) }
        catch { AppLog.error("could not retire a covered wallpaper choice: \(error.localizedDescription)") }
    }

    func forgetWallpapers(_ ids: Set<String>) throws {
        // This is an explicit deletion/cleanup. A rescan that temporarily cannot see
        // a project does not call this and its original assignment stays recoverable.
        let removed = focusRestore.compactMap { display, record -> String? in
            guard let id = record.before.wallpaperID, ids.contains(id) else { return nil }
            return display
        }
        try updateFocusRestore {
            if let id = $0.before.wallpaperID, ids.contains(id) { $0.before.wallpaperID = nil }
            $0.before.playlist = $0.before.playlist.removing(ids)
            $0.expectedPlaylist = $0.expectedPlaylist.removing(ids)
        }
        for display in removed where retryKey(for: display)?.hasPrefix("restore:") == true {
            retireFailure(on: display, unless: nil)
        }
        for display in Array(configurations.keys) {
            if display == Self.globalDisplayID {
                if let target = globalBatteryTarget, target.kind == .wallpaper, ids.contains(target.id) {
                    try setGlobalBatteryTarget(nil)
                }
                continue
            }
            try update(display) { value in
                value.rules.removeAll { $0.target.kind == .wallpaper && ids.contains($0.target.id) }
                if let target = value.light, target.kind == .wallpaper, ids.contains(target.id) { value.light = nil }
                if let target = value.dark, target.kind == .wallpaper, ids.contains(target.id) { value.dark = nil }
                if let target = value.batteryTarget, target.kind == .wallpaper, ids.contains(target.id) {
                    value.batteryTarget = nil
                }
                value.spaces = value.spaces.filter { $0.value.kind != .wallpaper || !ids.contains($0.value.id) }
            }
        }
        if !removed.isEmpty { changed() }
    }

    /// Editing a saved plan edits its active copies. That is neither a manual replacement of the
    /// temporary Focus playlist nor a reason to bring the old settings back after the Focus.
    func updatePlan(_ id: String, to playlist: DisplayPlaylist) throws {
        func edited(_ old: DisplayPlaylist) -> DisplayPlaylist {
            guard old.planID == id else { return old }
            var new = playlist
            new.planID = id
            if old.mode == .off { new.mode = .off }
            return new
        }
        try updateFocusRestore {
            $0.before.playlist = edited($0.before.playlist)
            $0.expectedPlaylist = edited($0.expectedPlaylist)
        }
    }

    /// Deleting a saved plan turns it off where it plays (`PlaylistStore.deletePlan`). That is not a
    /// manual replacement of the temporary Focus playlist, and the Focus must not bring the plan back.
    func forgetPlan(_ id: String) throws {
        try updateFocusRestore {
            if $0.before.playlist.planID == id {
                $0.before.playlist = DisplayPlaylist()
                $0.before.wasUserPaused = nil
            }
            if $0.expectedPlaylist.planID == id {
                $0.expectedPlaylist = DisplayPlaylist()
                $0.expectedUserPause = nil
            }
        }
    }

    /// A sync that removes a saved plan leaves its displays playing their own copies, and so does the Focus.
    func detachPlans(_ ids: Set<String>) throws {
        func detached(_ playlist: DisplayPlaylist) -> DisplayPlaylist {
            var playlist = playlist
            if let id = playlist.planID, ids.contains(id) { playlist.planID = nil }
            return playlist
        }
        try updateFocusRestore {
            $0.before.playlist = detached($0.before.playlist)
            $0.expectedPlaylist = detached($0.expectedPlaylist)
        }
    }

    private func updateFocusRestore(_ change: (inout FocusWallpaperRestore) -> Void) throws {
        let updated = focusRestore.mapValues { record in
            var record = record
            change(&record)
            return record
        }
        guard updated != focusRestore else { return }
        let data = try PreservedJSON.writeObject(updated, keeping: unreadFocusRestore)
        focusRestore = updated
        defaults.set(data, forKey: Self.focusRestoreKey)
        statusChanged()
    }

    nonisolated static func validateConfigurations(_ data: Data) throws {
        guard data.count <= 2 * 1024 * 1024 else { throw invalid() }
        let records = try JSONDecoder().decode([String: DisplayWallpaperAutomation].self, from: data)
        guard records.count <= displayLimit, records.allSatisfy({ validDisplay($0.key) && $0.value.isValid }) else { throw invalid() }
    }

    /// The most displays the store keeps rules for, the unread ones among them.
    nonisolated private static let displayLimit = 64
    nonisolated private static func validDisplay(_ id: String) -> Bool { !id.isEmpty && id.count <= 2048 && !id.contains("\0") }
    nonisolated private static func invalid() -> AutomationError {
        AutomationError(message: String(localized: "Choose a valid display, time, weekday and wallpaper or saved playlist."))
    }
    private func persistHandled() {
        if let data = try? JSONEncoder().encode(handled) { defaults.set(data, forKey: Self.handledKey) }
    }
    private func persistManualSelections() {
        persistOccurrences(manualSelections, forKey: Self.manualSelectionsKey)
    }
    private func persistFailures() {
        persistOccurrences(errors.keys, forKey: Self.failuresKey)
    }
    private func persistOccurrences(_ displays: some Collection<String>, forKey preference: String) {
        guard !displays.isEmpty else {
            defaults.removeObject(forKey: preference)
            return
        }
        var records: [String: String] = [:]
        for display in displays.sorted().prefix(Self.displayLimit) {
            if let key = handled[display], Self.validDisplay(display), key.count <= 4096 {
                records[display] = key
            }
        }
        if let data = try? JSONEncoder().encode(records), data.count <= 2 * 1024 * 1024 {
            defaults.set(data, forKey: preference)
        } else {
            defaults.removeObject(forKey: preference)
        }
    }
    private func changed() { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }
    private func statusChanged() { NotificationCenter.default.post(name: Self.statusChangedNotification, object: self) }
}
