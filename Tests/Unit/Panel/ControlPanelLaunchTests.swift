import Foundation
import XCTest

@testable import WallpaperMachine

final class ControlPanelLaunchTests: XCTestCase {
    func testLoginLaunchKeepsThePanelClosedOnceSetUp() {
        XCTAssertFalse(ControlPanelLaunch.opensPanel(
            launchEvent: Self.openApplication(launchedAs: keyAELaunchedAsLogInItem),
            welcomeSeen: true, startupFailed: false))
    }

    func testOtherLaunchesOpenThePanel() {
        let launches: [(String, NSAppleEventDescriptor?)] = [
            ("Finder or Dock", Self.openApplication(launchedAs: nil)),
            ("service item", Self.openApplication(launchedAs: keyAELaunchedAsServiceItem)),
            ("opened documents", NSAppleEventDescriptor(
                eventClass: kCoreEventClass, eventID: AEEventID(kAEOpenDocuments),
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID))),
            ("no launch event", nil),
        ]
        for (name, event) in launches {
            XCTAssertTrue(ControlPanelLaunch.opensPanel(launchEvent: event, welcomeSeen: true, startupFailed: false), name)
        }
    }

    func testLoginLaunchStillOpensThePanelWhenTheUserHasSomethingToDo() {
        let login = Self.openApplication(launchedAs: keyAELaunchedAsLogInItem)
        XCTAssertTrue(ControlPanelLaunch.opensPanel(launchEvent: login, welcomeSeen: false, startupFailed: false),
                      "The welcome guide is unfinished")
        XCTAssertTrue(ControlPanelLaunch.opensPanel(launchEvent: login, welcomeSeen: true, startupFailed: true),
                      "The renderer failed to start")
    }

    func testAMeasurementLaunchKeepsThePanelClosedOnceSetUp() {
        let measured = [ControlPanelLaunch.panelAtLaunchKey: "0"]
        let launches: [(String, NSAppleEventDescriptor?)] = [
            ("Finder or open", Self.openApplication(launchedAs: nil)),
            ("no launch event", nil),
        ]
        for (name, event) in launches {
            XCTAssertFalse(ControlPanelLaunch.opensPanel(
                launchEvent: event, welcomeSeen: true, startupFailed: false, environment: measured), name)
        }
    }

    func testAMeasurementLaunchStillOpensThePanelWhenTheUserHasSomethingToDo() {
        let measured = [ControlPanelLaunch.panelAtLaunchKey: "0"]
        let launch = Self.openApplication(launchedAs: nil)
        XCTAssertTrue(ControlPanelLaunch.opensPanel(
            launchEvent: launch, welcomeSeen: false, startupFailed: false, environment: measured),
            "The welcome guide is unfinished")
        XCTAssertTrue(ControlPanelLaunch.opensPanel(
            launchEvent: launch, welcomeSeen: true, startupFailed: true, environment: measured),
            "The renderer failed to start")
    }

    func testOnlyAnExplicitZeroKeepsThePanelClosed() {
        let launch = Self.openApplication(launchedAs: nil)
        for value in ["1", "", "false", "no"] {
            XCTAssertTrue(ControlPanelLaunch.opensPanel(
                launchEvent: launch, welcomeSeen: true, startupFailed: false,
                environment: [ControlPanelLaunch.panelAtLaunchKey: value]), value)
        }
    }

    private static let agent = "/System/Library/PrivateFrameworks/VoiceShortcuts.framework/Support/siriactionsd"

    private func reopen() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
    }

    func testBackgroundReopenDoesNotConsumeNextUserOpen() {
        let event = reopen()
        for expected in [nil, false] as [Bool?] {
            if let expected {
                event.setParam(NSAppleEventDescriptor(boolean: expected), forKeyword: kAEApplicationActivationExpected)
            }
            XCTAssertTrue(ControlPanelLaunch.isBackgroundAutomationReopen(event) { _ in Self.agent })
        }
        for path in ["/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock",
                     "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                     "/tmp/siriactionsd", nil] {
            XCTAssertFalse(ControlPanelLaunch.isBackgroundAutomationReopen(reopen()) { _ in path })
        }
    }

    func testExplicitActivationAndUnidentifiedEventsKeepNormalBehavior() {
        let event = reopen()
        event.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: kAEApplicationActivationExpected)
        XCTAssertFalse(ControlPanelLaunch.isBackgroundAutomationReopen(event) { _ in Self.agent })
        let attribute = reopen()
        attribute.setAttribute(NSAppleEventDescriptor(boolean: true), forKeyword: kAEApplicationActivationExpected)
        XCTAssertFalse(ControlPanelLaunch.isBackgroundAutomationReopen(attribute) { _ in Self.agent })
        // The sender PID is read-only and absent on locally constructed events.
        XCTAssertFalse(ControlPanelLaunch.isBackgroundAutomationReopen(reopen()))
        for other in [Self.openApplication(launchedAs: nil), nil] {
            XCTAssertFalse(ControlPanelLaunch.isBackgroundAutomationReopen(other) { _ in Self.agent })
        }
    }

    private static func openApplication(launchedAs property: OSType?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let property {
            event.setParam(NSAppleEventDescriptor(enumCode: property), forKeyword: keyAEPropData)
        }
        return event
    }
}
