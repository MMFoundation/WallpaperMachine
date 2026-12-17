import AppKit
import XCTest

@testable import WallpaperMachine

@MainActor
final class DesktopClickRevealMonitorTests: XCTestCase {
    /// Feed events directly to the observer. No global monitor, Finder restart or Dock command.
    @MainActor
    private final class Clicks {
        let monitor = DesktopClickRevealMonitor()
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

    func testTwoIndependentSingleClicksToggleOutAndBack() throws {
        let clicks = Clicks()
        try clicks.send(.leftMouseDown)
        XCTAssertEqual(clicks.requests, 0)
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 1)
        try clicks.send(.leftMouseDown)
        XCTAssertEqual(clicks.requests, 1)
        try clicks.send(.leftMouseUp)
        XCTAssertEqual(clicks.requests, 2)
    }

    func testDoubleClickTogglesImmediatelyOnTheFirstReleaseOnly() throws {
        let clicks = Clicks()
        try clicks.send(.leftMouseDown, count: 1)
        XCTAssertEqual(clicks.requests, 0)
        try clicks.send(.leftMouseUp, count: 1)
        XCTAssertEqual(clicks.requests, 1)
        try clicks.send(.leftMouseDown, count: 2)
        XCTAssertEqual(clicks.requests, 1)
        try clicks.send(.leftMouseUp, count: 2)
        XCTAssertEqual(clicks.requests, 1)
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
