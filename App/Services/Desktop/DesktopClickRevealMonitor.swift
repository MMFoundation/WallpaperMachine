import AppKit

/// With CreateDesktop off there can be no Finder window to receive the click. Observe
/// unclaimed clicks only while icons are hidden. Never cover the desktop or consume input.
@MainActor
final class DesktopClickRevealMonitor {
    typealias InstallMonitor = @MainActor (@escaping @MainActor (NSEvent) -> Void) -> (@MainActor () -> Void)?

    private let installMonitor: InstallMonitor
    private let workspace = NSWorkspace.shared.notificationCenter
    private var launchObserver: NSObjectProtocol?
    private var iconsObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var removeMonitor: (@MainActor () -> Void)?
    private var press: NSPoint?

    init(installMonitor: InstallMonitor? = nil) {
        self.installMonitor = installMonitor ?? { handler in
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            guard let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
                MainActor.assumeIsolated { handler(event) }
            }) else { return nil }
            return { NSEvent.removeMonitor(token) }
        }
    }

    func start(spaces: WallpaperSpaceMonitor) {
        guard launchObserver == nil, DesktopActions.current.toggleShowDesktop != nil else { return }
        // Finder reads CreateDesktop on launch, including after a change made outside the app.
        launchObserver = workspace.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == FinderDesktopIcons.bundleIdentifier { self?.sync(spaces: spaces) }
            }
        }
        iconsObserver = NotificationCenter.default.addObserver(
            forName: FinderDesktopIcons.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync(spaces: spaces) }
        }
        spaceObserver = NotificationCenter.default.addObserver(
            forName: WallpaperSpaceMonitor.didChangeNotification, object: spaces, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.press = nil }
        }
        sync(spaces: spaces)
    }

    func stop() {
        if let launchObserver { workspace.removeObserver(launchObserver) }
        if let iconsObserver { NotificationCenter.default.removeObserver(iconsObserver) }
        if let spaceObserver { NotificationCenter.default.removeObserver(spaceObserver) }
        launchObserver = nil
        iconsObserver = nil
        spaceObserver = nil
        stopMonitoring()
    }

    private func sync(spaces: WallpaperSpaceMonitor) {
        guard !FinderDesktopIcons().areShown else {
            stopMonitoring()
            return
        }
        press = nil
        guard removeMonitor == nil else { return }
        removeMonitor = installMonitor { [weak self] event in
            guard let self, self.removeMonitor != nil else { return }
            self.handle(event, isEmptyDesktop: { Self.isEmptyDesktop($0, in: spaces) },
                        revealEnabled: DesktopClickRevealPreference.isEnabled)
        }
    }

    private func stopMonitoring() {
        removeMonitor?()
        removeMonitor = nil
        press = nil
    }

    /// Require both ends of a plain click. A release alone could have started in another
    /// application, and a window that closed on mouse-down may already be gone at hit test.
    /// Act on the first release immediately and ignore subsequent clicks in the same sequence.
    func handle(_ event: NSEvent, isEmptyDesktop: (NSPoint) -> Bool, revealEnabled: @autoclosure () -> Bool) {
        let start = press
        press = nil
        guard event.type == .leftMouseDown || (event.type == .leftMouseUp && start != nil),
              event.clickCount == 1,
              event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]),
              let cg = event.cgEvent,
              cg.getIntegerValueField(.mouseEventWindowUnderMousePointer) == 0,
              cg.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 0,
              isEmptyDesktop(event.locationInWindow), revealEnabled(), !FinderDesktopIcons().areShown
        else { return }
        if event.type == .leftMouseDown {
            press = event.locationInWindow
        } else if let start, hypot(start.x - event.locationInWindow.x, start.y - event.locationInWindow.y) <= 4 {
            DesktopActions.current.toggleShowDesktop?()
        }
    }

    /// Global events use screen coordinates. A zero recorded target can also mean a
    /// missing field, so confirm it with AppKit before treating the point as empty.
    private static func isEmptyDesktop(_ point: NSPoint, in spaces: WallpaperSpaceMonitor) -> Bool {
        let screen = NSScreen.screens.first { $0.frame.contains(point) }
        return isEmptyDesktop(displayID: screen.flatMap(SystemDisplays.id(of:)), in: spaces) {
            NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        }
    }

    /// Moving windows requires a known desktop on the clicked display. The window
    /// auditor deliberately treats missing Space information more permissively.
    static func isEmptyDesktop(displayID: UInt32?, in monitor: WallpaperSpaceMonitor, hitTest: () -> Int) -> Bool {
        guard monitor.available, let displayID, let display = monitor.displays[String(displayID)],
              let current = display.current, display.spaces.contains(where: { $0.id == current }) else { return false }
        return hitTest() == 0
    }

    /// The same Dock notification Mission Control sends for Show Desktop. The private
    /// entry point is optional. The system owns both directions of the animation.
    static let systemToggle: (() -> Void)? = {
        typealias Send = @convention(c) (CFString, CFTypeRef?) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else {
            return nil
        }
        let send = unsafeBitCast(symbol, to: Send.self)
        return { send("com.apple.showdesktop.awake" as CFString, nil) }
    }()
}
