import Foundation

/// Presentation Mode contributes temporary policy actions. The renderer and playback preferences
/// retain the user's own Pause and Mute, even if the process exits before the presentation ends.
@MainActor
final class PresentationModeController {
    nonisolated static let hidesDesktopIconsKey = "WallpaperMachine.presentationHidesDesktopIcons"
    /// Local only. A backup or sync on another Mac must never request a Finder change.
    nonisolated static let iconRecoveryKey = "WallpaperMachine.presentationHiddenDesktopIcons"
    static let didChangeNotification = Notification.Name("WallpaperMachine.presentationModeDidChange")
    private static weak var activeController: PresentationModeController?

    private let defaults: UserDefaults
    private let areDesktopWidgetsHidden: @MainActor () -> Bool
    private let setDesktopWidgetsHidden: @MainActor (Bool) -> Void
    private let areDesktopIconsShown: @MainActor () -> Bool
    private let setDesktopIconsShown: @MainActor (Bool) throws -> Bool
    private var hidDesktopIcons = false
    private var hidWidgets = false

    private(set) var isActive = false
    var playbackActions: Set<AppRuleAction> { isActive ? [.pause, .mute] : [] }
    var onChange: (@MainActor () -> Void)?

    init(
        defaults: UserDefaults = ClientPreferences.defaults,
        areDesktopWidgetsHidden: @escaping @MainActor () -> Bool,
        setDesktopWidgetsHidden: @escaping @MainActor (Bool) -> Void,
        areDesktopIconsShown: @escaping @MainActor () -> Bool = { FinderDesktopIcons().areShown },
        setDesktopIconsShown: @escaping @MainActor (Bool) throws -> Bool = { try FinderDesktopIcons().setShown($0) }
    ) {
        self.defaults = defaults
        self.areDesktopWidgetsHidden = areDesktopWidgetsHidden
        self.setDesktopWidgetsHidden = setDesktopWidgetsHidden
        self.areDesktopIconsShown = areDesktopIconsShown
        self.setDesktopIconsShown = setDesktopIconsShown
    }

    static func hidesDesktopIcons(in defaults: UserDefaults = ClientPreferences.defaults) -> Bool {
        defaults.object(forKey: hidesDesktopIconsKey) as? Bool ?? false
    }

    static func setHidesDesktopIcons(_ hide: Bool, in defaults: UserDefaults = ClientPreferences.defaults) {
        guard hide != hidesDesktopIcons(in: defaults) else { return }
        defaults.set(hide, forKey: hidesDesktopIconsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// No Finder access on launch or when drawing the recovery offer. A current presentation
    /// restores its own icons when it ends, so a stale button must not interrupt it.
    static func hasPendingIconRecovery(in defaults: UserDefaults = ClientPreferences.defaults) -> Bool {
        activeController?.isActive != true && defaults.bool(forKey: iconRecoveryKey)
    }

    static func resolveIconRecovery(
        restore: Bool, in defaults: UserDefaults = ClientPreferences.defaults,
        setDesktopIconsShown: @MainActor (Bool) throws -> Void = { try FinderDesktopIcons().setShown($0) }
    ) throws {
        guard hasPendingIconRecovery(in: defaults) else { return }
        defer { NotificationCenter.default.post(name: didChangeNotification, object: nil) }
        if restore {
            try restoreIcons(in: defaults, using: setDesktopIconsShown)
        } else {
            defaults.removeObject(forKey: iconRecoveryKey)
        }
    }

    private static func restoreIcons(in defaults: UserDefaults, using setShown: (Bool) throws -> Void) throws {
        do { try setShown(true) }
        catch let error as FinderDesktopIcons.RestartFailed {
            // The write succeeded and Finder will pick it up on its next start.
            defaults.removeObject(forKey: iconRecoveryKey)
            throw error
        }
        defaults.removeObject(forKey: iconRecoveryKey)
    }

    func toggle() async throws {
        if isActive { try await deactivate() }
        else { try await activate() }
    }

    func activate() async throws {
        guard !isActive else { return }
        isActive = true
        Self.activeController = self
        hidWidgets = !areDesktopWidgetsHidden()
        if hidWidgets { setDesktopWidgetsHidden(true) }
        defer {
            AppLog.info("presentation mode: entered (hidDesktopIcons=\(hidDesktopIcons))")
            notifyChanged()
        }
        guard Self.hidesDesktopIcons(in: defaults), areDesktopIconsShown() else { return }
        // Finder reads the preference again when writing. If another action hid it
        // between the two reads, this presentation never acquired ownership.
        do { guard try setDesktopIconsShown(false) else { return } }
        catch let error as FinderDesktopIcons.RestartFailed {
            // The preference is already hidden. Keep the recovery offer even if Finder stayed up.
            recordHiddenIcons()
            throw error
        }
        recordHiddenIcons()
    }

    private func recordHiddenIcons() {
        hidDesktopIcons = true
        defaults.set(true, forKey: Self.iconRecoveryKey)
    }

    func deactivate() async throws {
        guard isActive else { return }
        isActive = false
        if Self.activeController === self { Self.activeController = nil }
        defer {
            AppLog.info("presentation mode: exited")
            notifyChanged()
        }
        if hidWidgets { setDesktopWidgetsHidden(false) }
        hidWidgets = false
        if hidDesktopIcons {
            hidDesktopIcons = false
            try Self.restoreIcons(in: defaults) { _ = try setDesktopIconsShown($0) }
        }
    }

    /// Quit tears down the presentation policy and widgets. Never resume renderers or restart
    /// Finder here. Keep our marker until the user chooses Restore or Keep Hidden.
    func prepareForTermination() {
        if Self.activeController === self { Self.activeController = nil }
        isActive = false
        hidDesktopIcons = false
        hidWidgets = false
    }

    private func notifyChanged() {
        onChange?()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
