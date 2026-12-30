import XCTest
@testable import WallpaperMachine

/// A presentation changes the effective policy only. Every interaction with Finder is injected.
@MainActor
final class PresentationModeControllerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var widgetsHidden = false
    private var iconsShown = true
    private var iconReads = 0
    private var iconWrites: [Bool] = []
    private var refuseWrites = false
    private var failRestart = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try TemporaryDefaults.make(for: self).defaults
    }

    private func setIcons(_ shown: Bool) throws {
        iconWrites.append(shown)
        if refuseWrites { throw FinderDesktopIcons.WriteRefused() }
        iconsShown = shown
        if failRestart { throw FinderDesktopIcons.RestartFailed() }
    }

    private func makeController() -> PresentationModeController {
        PresentationModeController(
            defaults: defaults,
            areDesktopWidgetsHidden: { self.widgetsHidden },
            setDesktopWidgetsHidden: { self.widgetsHidden = $0 },
            areDesktopIconsShown: { self.iconReads += 1; return self.iconsShown },
            setDesktopIconsShown: { try self.setIcons($0); return true })
    }

    func testDefaultPresentationModePausesMutesHidesWidgetsAndLeavesFinderUntouched() async throws {
        XCTAssertFalse(PresentationModeController.hidesDesktopIcons(in: defaults))
        let controller = makeController()
        var changes = 0
        controller.onChange = { changes += 1 }
        try await controller.toggle()
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.playbackActions, [.pause, .mute])
        XCTAssertTrue(widgetsHidden)
        XCTAssertEqual(changes, 1)
        try await controller.toggle()
        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(controller.playbackActions.isEmpty)
        XCTAssertFalse(widgetsHidden)
        XCTAssertEqual(iconReads, 0)
        XCTAssertTrue(iconWrites.isEmpty)
        XCTAssertEqual(changes, 2)
    }

    func testPolicyComposesPresentationWithAnotherPauseAndRestoresOnlyItsOwnMute() async throws {
        let mode = makeController()
        var otherRule: Set<AppRuleAction> = []
        let policy = WallpaperPresentationPolicy(
            workspaceCenter: NotificationCenter(), lockCenter: NotificationCenter(), windowCenter: NotificationCenter(),
            surfaces: { [] }, spaceTopology: { [:] }, sessionState: { .init(locked: false, onConsole: true) },
            displaysAsleepProbe: { false }, appRuleActions: { otherRule.union(mode.playbackActions) },
            coveredDisplays: { [] }, nonDesktopDisplays: { [] }, screenLayout: { [] },
            occlusionSettleDelay: .zero, applyGlobal: { _, done in done(.success(())) },
            applyAudio: { _, done in done(.success(())) }, applyDisplay: { _, _, done in done(.success(())) })
        mode.onChange = { [weak policy] in policy?.evaluate() }
        policy.start(); defer { policy.stop() }
        try await mode.activate()
        XCTAssertTrue(policy.isSuspended)
        XCTAssertTrue(policy.isAudioSuppressed)
        otherRule = [.pause]
        try await mode.deactivate()
        XCTAssertTrue(policy.isSuspended, "another rule remains active")
        XCTAssertFalse(policy.isAudioSuppressed)
        otherRule = []
        policy.evaluate()
        XCTAssertFalse(policy.isSuspended)
        XCTAssertEqual(iconReads, 0)
    }

    func testPresentationModePreservesAlreadyPausedMutedAndHiddenStatesOnRestore() async throws {
        widgetsHidden = true
        let preferences = PlaybackPreferences(defaults: defaults)
        preferences.wallpapersMuted = true
        let controller = makeController()
        try await controller.activate()
        try await controller.deactivate()
        XCTAssertTrue(widgetsHidden)
        XCTAssertTrue(preferences.wallpapersMuted)
        XCTAssertTrue(controller.playbackActions.isEmpty)
    }

    func testQuitDuringPresentationRemovesOnlyTransientPolicyWithoutSavingManualPauseOrMute() async throws {
        for startingPaused in [false, true] {
            let preferences = PlaybackPreferences(defaults: defaults)
            preferences.wallpapersMuted = startingPaused
            let controller = makeController()
            // These policy and manual inputs are independent even when both are holding playback.
            let manual: Set<AppRuleAction> = startingPaused ? [.pause] : []
            try await controller.activate()
            XCTAssertTrue(manual.union(controller.playbackActions).contains(.pause))
            XCTAssertEqual(preferences.wallpapersMuted, startingPaused)
            controller.prepareForTermination()
            controller.prepareForTermination()
            let reopened = makeController()
            XCTAssertFalse(reopened.isActive)
            XCTAssertEqual(manual.union(reopened.playbackActions).contains(.pause), startingPaused)
            XCTAssertEqual(PlaybackPreferences(defaults: defaults).wallpapersMuted, startingPaused)
            XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
            XCTAssertEqual(iconReads, 0)
            XCTAssertTrue(iconWrites.isEmpty)
        }
    }

    func testOptInDesktopIconsHidesAndRestoresOnlyWhenIconsWereOriginallyShown() async throws {
        PresentationModeController.setHidesDesktopIcons(true, in: defaults)
        let controller = makeController()
        try await controller.activate()
        XCTAssertFalse(iconsShown)
        XCTAssertEqual(iconWrites, [false])
        XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
        try PresentationModeController.resolveIconRecovery(restore: true, in: defaults, setDesktopIconsShown: setIcons)
        XCTAssertEqual(iconWrites, [false], "a stale button cannot exit a live presentation")
        try await controller.deactivate()
        XCTAssertTrue(iconsShown)
        XCTAssertEqual(iconWrites, [false, true])
        XCTAssertNil(defaults.object(forKey: PresentationModeController.iconRecoveryKey))
        iconsShown = false
        iconWrites = []
        try await controller.activate()
        controller.prepareForTermination()
        XCTAssertFalse(iconsShown)
        XCTAssertEqual(iconWrites, [])
        XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
    }

    func testAbandonedPresentationOffersRecoveryOnlyAfterItEndsAndWaitsForUserChoice() async throws {
        PresentationModeController.setHidesDesktopIcons(true, in: defaults)
        for restore in [true, false] {
            iconsShown = true
            iconWrites = []
            let controller = makeController()
            try await controller.activate()
            controller.prepareForTermination()
            XCTAssertEqual(iconWrites, [false], "no Finder restart at quit")
            let reads = iconReads
            let reopened = makeController()
            XCTAssertFalse(reopened.isActive)
            XCTAssertTrue(PresentationModeController.hasPendingIconRecovery(in: defaults))
            XCTAssertEqual(iconReads, reads, "no Finder inspection just to offer recovery")
            XCTAssertEqual(iconWrites, [false])
            try PresentationModeController.resolveIconRecovery(restore: restore, in: defaults, setDesktopIconsShown: setIcons)
            XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
            try PresentationModeController.resolveIconRecovery(restore: true, in: defaults, setDesktopIconsShown: setIcons)
            XCTAssertEqual(iconWrites, restore ? [false, true] : [false])
            XCTAssertEqual(iconsShown, restore)
        }
    }

    func testNoRecoveryOrRestoreWhenAnotherActionAlreadyHidTheIconsBeforeTheWrite() async throws {
        PresentationModeController.setHidesDesktopIcons(true, in: defaults)
        let controller = PresentationModeController(
            defaults: defaults, areDesktopWidgetsHidden: { false }, setDesktopWidgetsHidden: { _ in },
            areDesktopIconsShown: { true },
            setDesktopIconsShown: { shown in
                XCTAssertFalse(shown, "an unchanged preference is never ours to restore")
                return false
            })
        try await controller.activate()
        try await controller.deactivate()
        XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
    }

    func testIconRecoveryTracksSuccessfulWritesEvenIfRestartFailsAndRetainsARefusedRestore() async throws {
        PresentationModeController.setHidesDesktopIcons(true, in: defaults)
        let controller = makeController()
        refuseWrites = true
        do { try await controller.activate(); XCTFail("the preference write failed") }
        catch { XCTAssertTrue(error is FinderDesktopIcons.WriteRefused) }
        try await controller.deactivate()
        XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
        refuseWrites = false
        failRestart = true
        do { try await controller.activate(); XCTFail("the Finder restart failed") }
        catch { XCTAssertTrue(error is FinderDesktopIcons.RestartFailed) }
        XCTAssertFalse(iconsShown)
        refuseWrites = true
        do { try await controller.deactivate(); XCTFail("the restore write failed") }
        catch { XCTAssertTrue(error is FinderDesktopIcons.WriteRefused) }
        XCTAssertTrue(controller.playbackActions.isEmpty)
        XCTAssertTrue(PresentationModeController.hasPendingIconRecovery(in: defaults))
        refuseWrites = false
        XCTAssertThrowsError(try PresentationModeController.resolveIconRecovery(
            restore: true, in: defaults, setDesktopIconsShown: setIcons))
        XCTAssertTrue(iconsShown)
        XCTAssertFalse(PresentationModeController.hasPendingIconRecovery(in: defaults))
    }

    func testRepeatedActivationAndDeactivationDoNotOverwriteTheOriginalState() async throws {
        PresentationModeController.setHidesDesktopIcons(true, in: defaults)
        let controller = makeController()
        try await controller.activate()
        try await controller.activate()
        try await controller.deactivate()
        try await controller.deactivate()
        XCTAssertEqual(iconWrites, [false, true])
        XCTAssertFalse(widgetsHidden)
        XCTAssertFalse(controller.isActive)
    }
}
