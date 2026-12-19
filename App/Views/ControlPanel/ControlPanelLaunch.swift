import Foundation

/// Decides whether the control panel opens when the app starts.
///
/// Started as a login item, the app keeps to the menu bar: wallpapers play without the panel,
/// and the status item or reopening the app brings it back. The panel still opens when the
/// user has something to finish or fix: the welcome guide they have not completed, or a
/// renderer that failed to start.
enum ControlPanelLaunch {
    /// `WALLPAPER_MACHINE_PANEL_AT_LAUNCH=0` keeps the panel closed at any launch, the way a
    /// login launch does, so a power measurement sees the wallpaper alone
    /// (docs/testing/power-benchmark.md). It changes nothing the panel would open for: an
    /// unfinished welcome guide or a failed start still opens it.
    static let panelAtLaunchKey = "WALLPAPER_MACHINE_PANEL_AT_LAUNCH"

    /// `launchEvent` is the Apple event the app is launching under; read it synchronously in
    /// `applicationDidFinishLaunching`, since it is only current while that event is handled.
    /// `environment` is the process environment, read once at that launch.
    static func opensPanel(
        launchEvent: NSAppleEventDescriptor?, welcomeSeen: Bool, startupFailed: Bool,
        environment: [String: String] = [:]
    ) -> Bool {
        let staysInMenuBar = isLoginItemLaunch(launchEvent) || environment[panelAtLaunchKey] == "0"
        return !staysInMenuBar || !welcomeSeen || startupFailed
    }

    /// The first Focus filter delivery can send a reopen before the intent runs.
    /// Inspect the current event synchronously. Never consume a subsequent Dock or Finder click.
    static func isBackgroundAutomationReopen(
        _ event: NSAppleEventDescriptor?,
        senderPath: (NSAppleEventDescriptor) -> String? = { event in
            QuitRequester.senderPID(of: event).flatMap(InstanceHandOff.executablePath(ofProcess:))
        }
    ) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEReopenApplication,
              event.paramDescriptor(forKeyword: kAEApplicationActivationExpected)?.booleanValue != true,
              event.attributeDescriptor(forKeyword: kAEApplicationActivationExpected)?.booleanValue != true,
              let path = senderPath(event) else { return false }
        // Both agents can deliver a reopen. Neither identifies the specific intent.
        if path == "/usr/libexec/linkd" { return true }
        return path.hasPrefix("/System/Library/PrivateFrameworks/VoiceShortcuts.framework/")
            && path.hasSuffix("/Support/siriactionsd")
    }

    /// `SMAppService` cannot pass launch arguments, so the only sign of a login launch is the
    /// property the system attaches to the open-application event.
    static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// Both delegate callbacks can present the Library independently.
struct ControlPanelPresentation {
    private var pendingBackgroundActivation = false

    mutating func shouldOpenOnReopen(background: Bool) -> Bool {
        pendingBackgroundActivation = background
        return !background
    }

    mutating func shouldRestoreOnActivation(background: Bool, visible: Bool, minimized: Bool) -> Bool {
        defer { endReopenTurn() }
        return !background && !pendingBackgroundActivation && (!visible || minimized)
    }

    mutating func endReopenTurn() {
        pendingBackgroundActivation = false
    }
}
