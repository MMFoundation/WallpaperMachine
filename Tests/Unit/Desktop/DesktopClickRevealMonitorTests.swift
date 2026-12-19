import AppKit
import XCTest

@testable import WallpaperMachine

@MainActor
final class DesktopClickRevealMonitorTests: XCTestCase {
    /// Feed events directly to the observer. No global monitor, Finder restart or Dock command.
    @MainActor
    private final class Clicks {
        var registrations = 0
        lazy var monitor = DesktopClickRevealMonitor { [unowned self] _ in
            registrations += 1
            return { [unowned self] in registrations -= 1 }
        }
        var iconsShown = false
        var enabled = true
        var requests = 0
        var hits = 0

        func send(
            _ type: CGEventType, x: CGFloat = 10, window: Int64 = 0, receiver: Int64 = 0,
            empty: Bool = true, flags: CGEventFlags = [], count: Int64 = 1
        ) throws {
            let cg = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 20),
                mouseButton: .left))
            cg.setIntegerValueField(.mouseEventClickState, value: count)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: window)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: receiver)
            cg.flags = flags
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            let original = DesktopActions.current
            defer { DesktopActions.current = original }
            DesktopActions.current.finderDesktopPreference = { [unowned self] in iconsShown }
            DesktopActions.current.toggleShowDesktop = { [unowned self] in requests += 1 }
            monitor.handle(event, isEmptyDesktop: { _ in hits += 1; return empty }, revealEnabled: enabled)
        }
    }

    func testOnlyAnEmptyDesktopOnTheClickedDisplayQualifies() throws {
        let groups: [[String: Any]] = [
            ["Display Identifier": "first", "Current Space": ["uuid": ""],
             "Spaces": [["uuid": "", "type": 0]]],
            ["Display Identifier": "second", "Current Space": ["uuid": "app"],
             "Spaces": [["uuid": "desk", "type": 0], ["uuid": "app", "type": 4]]],
        ]
        let decoded = try XCTUnwrap(WallpaperSpaceMonitor.decode(
            groups: groups, displays: ["1": "first", "2": "second"]))
        var topology: [String: WallpaperDisplaySpaces]? = decoded
        let spaces = WallpaperSpaceMonitor(provider: { topology })
        defer { spaces.stop() }
        var hits = 0
        func qualifies(_ display: UInt32?, window: Int = 0) -> Bool {
            DesktopClickRevealMonitor.isEmptyDesktop(displayID: display, in: spaces) {
                hits += 1
                return window
            }
        }

        XCTAssertFalse(qualifies(1), "No Space information at startup")
        spaces.refresh()
        XCTAssertFalse(qualifies(nil), "No screen at the click location")
        XCTAssertFalse(qualifies(3), "The clicked display is missing from the topology")
        XCTAssertFalse(qualifies(2), "A desktop on another display cannot qualify a full-screen Space")
        XCTAssertEqual(hits, 0)
        XCTAssertTrue(qualifies(1), "A full-screen app on another display does not block this desktop")
        XCTAssertFalse(qualifies(1, window: 42))

        topology?["1"]?.current = "unknown"
        spaces.refresh()
        XCTAssertFalse(qualifies(1), "The active Space is absent from the list of desktops")
        topology = nil
        spaces.refresh()
        XCTAssertFalse(qualifies(1), "A failed refresh cannot reuse the previous desktop")
        XCTAssertEqual(hits, 2)
    }

    func testDesktopMonitoringTracksSpacesWithoutAnOpenLibrary() throws {
        let app = AppDelegate()
        XCTAssertNil(app.store)
        let workspace = NotificationCenter()
        var desktop = WallpaperDisplaySpaces(displayUUID: "first", spaces: [.init(id: "desk", number: 1)], current: "desk")
        let spaces = WallpaperSpaceMonitor(provider: { ["1": desktop] }, workspaceCenter: workspace,
                                           displayConfiguration: { .init(displays: []) })
        app.startDesktopMonitoring(spaces: spaces)
        defer { app.stopDesktopMonitoring() }
        let active = try XCTUnwrap(app.desktopSpaces)
        XCTAssertTrue(DesktopClickRevealMonitor.isEmptyDesktop(displayID: 1, in: active) { 0 })
        app.startDesktopMonitoring(spaces: WallpaperSpaceMonitor())
        XCTAssertTrue(app.desktopSpaces === active, "A second start must keep the original monitor")

        desktop.current = nil
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertFalse(DesktopClickRevealMonitor.isEmptyDesktop(displayID: 1, in: active) { 0 })

        app.stopDesktopMonitoring()
        desktop.current = "desk"
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertNil(active.displays["1"]?.current, "After shutdown, Space changes no longer reach the monitor")
    }

    func testIconChangesUpdateMonitoringWithoutFinderLaunching() throws {
        let clicks = Clicks()
        clicks.iconsShown = true
        let original = DesktopActions.current
        defer { clicks.monitor.stop(); DesktopActions.current = original }
        DesktopActions.current.toggleShowDesktop = { XCTFail("No clicks sent") }
        DesktopActions.current.finderDesktopPreference = { clicks.iconsShown }
        DesktopActions.current.setFinderDesktopPreference = { clicks.iconsShown = $0; return true }
        DesktopActions.current.restartFinder = {
            FinderDesktopIcons.restart(finders: [], end: { _ in XCTFail(); return 0 }, checkBackLater: { XCTFail() })
        }
        let icons = FinderDesktopIcons()
        clicks.monitor.start(spaces: WallpaperSpaceMonitor())
        XCTAssertEqual(clicks.registrations, 0)
        try icons.setShown(false)
        XCTAssertEqual(clicks.registrations, 1)
        try icons.setShown(true)
        XCTAssertEqual(clicks.registrations, 0)
        clicks.monitor.stop()
        try icons.setShown(false)
        XCTAssertEqual(clicks.registrations, 0, "A stopped monitor must ignore later writes")
    }

    func testSwitchingBetweenDesktopsCancelsAPendingClick() throws {
        let clicks = Clicks()
        let original = DesktopActions.current
        defer { clicks.monitor.stop(); DesktopActions.current = original }
        DesktopActions.current.toggleShowDesktop = { clicks.requests += 1 }
        DesktopActions.current.finderDesktopPreference = { clicks.iconsShown }
        var display = WallpaperDisplaySpaces(displayUUID: "first", spaces: [
            .init(id: "one", number: 1), .init(id: "two", number: 2)
        ], current: "one")
        let spaces = WallpaperSpaceMonitor(provider: { ["1": display] })
        spaces.refresh()
        clicks.monitor.start(spaces: spaces)
        XCTAssertEqual(clicks.registrations, 1)
        try clicks.send(.leftMouseDown)
        display.current = "two"
        spaces.refresh()
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 0)
        try clicks.send(.leftMouseDown)
        spaces.refresh()
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 1, "An unchanged desktop still accepts a click")
    }

    func testFirstReleaseTogglesImmediatelyAndOnlyAnIndependentClickTogglesBack() throws {
        let cases: [(secondCount: Int64, expected: Int)] = [(1, 2), (2, 1)]
        for (secondCount, expected) in cases {
            let clicks = Clicks()
            try clicks.send(.leftMouseDown)
            XCTAssertEqual(clicks.requests, 0)
            try clicks.send(.leftMouseUp)
            XCTAssertEqual(clicks.requests, 1, "No delay while waiting for a possible double-click")
            try clicks.send(.leftMouseDown, count: secondCount)
            XCTAssertEqual(clicks.requests, 1)
            try clicks.send(.leftMouseUp, count: secondCount)
            XCTAssertEqual(clicks.requests, expected, "Second click count: \(secondCount)")
        }
    }

    func testFinderAndTheClickPreferenceMustAllowBothEnds() throws {
        let clicks = Clicks()
        clicks.iconsShown = true
        try clicks.send(.leftMouseDown)
        clicks.iconsShown = false
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        clicks.enabled = false
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        clicks.enabled = true
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        clicks.iconsShown = true
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 0)
    }

    func testWindowTargetsAndMissingWindowFieldsAreCheckedSeparately() throws {
        let clicks = Clicks()
        try clicks.send(.leftMouseDown, window: 42)
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown, receiver: 42)
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.hits, 0, "Events with a recorded window need no synchronous hit test")
        try clicks.send(.leftMouseDown, empty: false)
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        try clicks.send(.leftMouseUp, empty: false)
        try clicks.send(.leftMouseDown)
        try clicks.send(.leftMouseUp, window: 42)
        XCTAssertEqual(clicks.requests, 0)
    }

    func testOrphanReleasesDragsModifiedClicksAndCancelledPressesDoNothing() throws {
        let clicks = Clicks()
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        try clicks.send(.leftMouseDragged)
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        try clicks.send(.leftMouseUp, x: 90)
        try clicks.send(.leftMouseDown, flags: .maskControl)
        try clicks.send(.leftMouseUp)
        try clicks.send(.leftMouseDown)
        clicks.monitor.stop()
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 0)
    }
}
