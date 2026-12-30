import XCTest
@testable import WallpaperMachine

/// Each row is backed by the same assignment and host fixtures as the Library.
/// These reads do not open a desktop surface or advance a playlist.
@MainActor
final class DisplayPlaybackTests: XCTestCase {
    private func fixture() async throws -> (BridgeStore, DisplayTransferTestBridge) {
        let bridge = DisplayTransferTestBridge(noPointer: .init())
        bridge.playbackState = .playing
        bridge.physicalIDs = ["primary": 1, "secondary": 2]
        bridge.sceneUpdateModes = [
            .init(displayId: 1, displayName: "Main", wallpaperId: "a", wallpaperTitle: "First",
                  mode: "continuous", reasons: [])
        ]
        bridge.bundleProvider = { [unowned bridge] in bridge.currentBundle }
        let store = BridgeStore(bridge: bridge)
        try await store.refreshAllAsync()
        return (store, bridge)
    }

    func testOneDisplayPlayingDoesNotImplyAnotherDisplayIsPlaying() async throws {
        let (store, bridge) = try await fixture()
        func other() -> DisplayPlayback { store.displayPlayback(for: "secondary") }
        XCTAssertTrue(store.displayPlayback(for: "primary").isPlaying)
        XCTAssertEqual(other().phase, .starting)
        bridge.assignments["secondary"] = nil
        try await store.refreshAllAsync()
        XCTAssertEqual(other().phase, .empty)
        bridge.assignments["secondary"] = "gone"
        try await store.refreshAllAsync()
        XCTAssertEqual(other().phase, .missing)
        XCTAssertEqual(other().recovery, .refresh)
        bridge.sceneUpdateModes.append(.init(displayId: 2, displayName: "Second", wallpaperId: "gone",
            wallpaperTitle: "", mode: "waiting_for_event", reasons: []))
        try await store.refreshAllAsync()
        XCTAssertTrue(other().isPlaying)
        XCTAssertTrue(other().isMissing)
        XCTAssertNotNil(other().detail)
        bridge.assignments["secondary"] = "b"
        bridge.held = ["b"]
        try await store.refreshAllAsync()
        XCTAssertEqual(other().phase, .held)
        XCTAssertEqual(other().recovery, .release)
        let history = store.history.entries
        await store.commands.run(slot: BridgeStore.activationSlot(displayId: "secondary")) {
            XCTAssertEqual(other().phase, .switching)
            XCTAssertNil(other().recovery)
        }
        XCTAssertEqual(store.history.entries, history)
        XCTAssertTrue(bridge.events.isEmpty)
    }

    func testStartupAndAChangedAudioWarningNeverInventAnotherLoad() async throws {
        let bridge = DisplayTransferTestBridge(noPointer: .init())
        bridge.playbackState = .playing
        bridge.physicalIDs = ["primary": 1, "secondary": 2]
        bridge.bundleProvider = { [unowned bridge] in bridge.currentBundle }
        let store = BridgeStore(bridge: bridge)
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .unavailable)
        try await store.refreshAllAsync()
        var ready = HostWallpaperState(kind: .nativeVideo, displayID: 1, wallpaperID: "a",
            startupRevision: 7, nativeAdmissionKey: 12, phase: .ready, message: nil)
        store.receiveHostState(ready)
        ready.message = "audio unavailable"
        store.receiveHostState(ready)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while bridge.hostStartupCalls.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(bridge.hostStartupCalls.count, 1)
        XCTAssertEqual(bridge.hostStartupCalls.first?.ready, true)
        XCTAssertEqual(store.displayPlayback(for: "primary").detail, "audio unavailable")
        ready.message = nil
        store.receiveHostState(ready)
        XCTAssertNil(store.displayPlayback(for: "primary").detail)
    }

    func testGlobalControlsNeedOneUsableDisplayAcrossBothPanels() async throws {
        let (store, bridge) = try await fixture()
        bridge.held = ["a", "b"]
        try await store.refreshAllAsync()
        let held = store.displayPlayback(for: "primary")
        XCTAssertFalse(held.allowsPlaybackControl)
        XCTAssertFalse(store.hasControllablePlayback())
        XCTAssertFalse(store.hasControllablePlayback(including: held))
        bridge.held = ["a"]
        try await store.refreshAllAsync()
        XCTAssertTrue(store.hasControllablePlayback())
        XCTAssertTrue(store.hasControllablePlayback(including: store.displayPlayback(for: "primary")))
        bridge.mirrors["secondary"] = "primary"
        try await store.refreshAllAsync()
        XCTAssertFalse(store.hasControllablePlayback())
    }

    func testAContinuousMetalSceneWaitsForItsFirstFrameUnlessItHasStopped() async throws {
        let (store, _) = try await fixture()
        store.settingsSnapshot.sceneRenderers = [
            .init(displayId: 1, displayName: "Main", wallpaperId: "a", wallpaperTitle: "First",
                  backend: "native_metal", failureStage: nil, failureReason: nil, videoPath: "none",
                  optimizationApplied: nil, qualityInForce: nil)
        ]
        store.settingsSnapshot.sceneUpdateModes[0].reasons = ["no_frame_yet"]
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .starting)
        store.settingsSnapshot.sceneUpdateModes[0].mode = "stopped_after_failure"
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .failed)
        XCTAssertEqual(store.displayPlayback(for: "primary").recovery, .retryScene)
        store.settingsSnapshot.sceneUpdateModes[0].mode = "continuous"
        store.settingsSnapshot.sceneUpdateModes[0].reasons = ["animation"]
        XCTAssertTrue(store.displayPlayback(for: "primary").isPlaying)
    }

    func testMirrorReportsItsOwnSurfaceButKeepsTheSourceAndLibraryNavigation() async throws {
        let (store, bridge) = try await fixture()
        bridge.assignments = ["primary": "a"]
        bridge.mirrors = ["secondary": "primary"]
        bridge.sceneUpdateModes.append(.init(displayId: 2, displayName: "Other", wallpaperId: "a",
            wallpaperTitle: "First", mode: "stopped_after_failure", reasons: ["no_frame_yet"]))
        try await store.refreshAllAsync()
        let panel = try PanelFixture(store: store, bridge: bridge, displayTitles: .renderer)
        panel.navigation.targetDisplayID = "secondary"
        let card = panel.controller.nowPlaying
        XCTAssertEqual(card.item?.id, "a")
        XCTAssertNotNil(card.showInLibraryLabel)
        XCTAssertFalse(card.canGoNext || card.canGoPrevious || card.canPickRandom)
        XCTAssertTrue(card.canTogglePlayback, "The independent screen is still playing")
        func mirror() -> DisplayPlayback { store.displayPlayback(for: "secondary") }
        XCTAssertEqual(mirror().phase, .mirroring)
        XCTAssertEqual(mirror().detail, L("Scene stopped after an error"))
        XCTAssertEqual(mirror().recovery, .displays)
        XCTAssertTrue(store.displayPlayback(for: "primary").isPlaying)
        store.settingsSnapshot.sceneUpdateModes[1].mode = "continuous"
        XCTAssertEqual(mirror().detail, L("Starting…"))
        store.settingsSnapshot.sceneUpdateModes[1].reasons = []
        XCTAssertNil(mirror().detail)
        store.displayPresentation.suspended = [2]
        XCTAssertEqual(mirror().detail, L("Paused while covered"))
        store.displayPresentation.suspended = []
        await store.commands.run(slot: BridgeStore.activationSlot(displayId: "primary")) {
            XCTAssertEqual(mirror().detail, L("Changing wallpaper…"))
        }
        store.retryHostWallpaper = { _, _ in XCTFail("A mirror cannot retry the wallpaper") }
        store.receiveHostState(.init(kind: .web, displayID: 2, wallpaperID: "a", startupRevision: 6,
            nativeAdmissionKey: nil, phase: .failed, message: "page failed", canRetry: true))
        XCTAssertTrue(mirror().detail?.contains("page failed") == true)
        XCTAssertEqual(mirror().recovery, .displays)
        XCTAssertFalse(mirror().isSelectable)
        XCTAssertTrue(store.displayPlayback(for: "primary").isPlaying)
        store.connectedPlaybackDisplays = { [2] }
        store.refreshPlaybackDisplays()
        XCTAssertEqual(mirror().status, L("Mirror source unavailable"))
        XCTAssertNil(mirror().detail)
        XCTAssertFalse(store.hasControllablePlayback())
        XCTAssertTrue(bridge.events.isEmpty)
        await panel.shutdown()
    }

    func testPhysicalConnectionMirrorAndRulePausesStaySeparate() async throws {
        let (store, bridge) = try await fixture()
        store.displayPresentation.suspended = [1]
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .suspended)
        store.displayPresentation.suspended = []
        store.appSnapshot.playbackState = .paused
        store.appSnapshot.autoPausedForBattery = true
        XCTAssertFalse(store.manualPlaybackPaused)
        XCTAssertEqual(store.displayPlayback(for: "primary").status, L("Paused on battery"))
        store.appSnapshot.autoPausedForBattery = false
        XCTAssertTrue(store.manualPlaybackPaused)
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .paused)
        store.appSnapshot.playbackState = .playing
        store.settingsSnapshot.batteryMode = .pause
        store.settingsSnapshot.onBatteryPower = true
        XCTAssertTrue(store.displayPlayback(for: "primary").isPlaying, "Play overrode the battery rule")
        bridge.mirrors = ["secondary": "primary"]
        try await store.refreshAllAsync()
        XCTAssertEqual(store.displayPlayback(for: "secondary").phase, .mirroring)
        XCTAssertFalse(store.displayPlayback(for: "secondary").isSelectable)
        bridge.eligible.remove("secondary")
        try await store.refreshAllAsync()
        XCTAssertEqual(store.displayPlayback(for: "secondary").phase, .disabled)
        store.connectedPlaybackDisplays = { [2] }
        store.refreshPlaybackDisplays()
        XCTAssertEqual(store.displayPlayback(for: "primary").phase, .disconnected)
        XCTAssertFalse(store.displayPlayback(for: "other").isSelectable)
    }

    func testFaultRecoveryRequiresTheCurrentWallpaperAndSurface() async throws {
        let (store, bridge) = try await fixture()
        let panel = try PanelFixture(store: store, bridge: bridge, displayTitles: .renderer)
        var retries: [String] = []
        store.retryHostWallpaper = { id, display in retries.append("\(id)@\(display)") }
        let fault = HostWallpaperState(kind: .web, displayID: 2, wallpaperID: "b",
            startupRevision: 1, nativeAdmissionKey: nil, phase: .failed, message: "page failed", canRetry: true)
        store.receiveHostState(fault)
        let original = panel.controller.displayPlayback(for: "secondary")
        XCTAssertEqual(original.phase, .failed)
        XCTAssertEqual(original.recovery, .retryWeb)
        try await panel.controller.recoverPlayback(original)
        XCTAssertEqual(retries, ["b@2"])
        var newer = fault
        newer.startupRevision = 2
        store.receiveHostState(newer)
        do {
            try await panel.controller.recoverPlayback(original)
            XCTFail("did not reject stale recovery")
        } catch {}
        XCTAssertEqual(retries, ["b@2"])
        newer.phase = .ready
        newer.message = "audio unavailable"
        store.receiveHostState(newer)
        let ready = panel.controller.displayPlayback(for: "secondary")
        XCTAssertTrue(ready.isPlaying)
        XCTAssertEqual(ready.detail, "audio unavailable")
        XCTAssertNil(ready.recovery)
        await panel.shutdown()
    }

    func testAutomaticSwitchKeepsTheInspectedFieldEnabledAndUnsentTextInPlace() async throws {
        let (store, bridge) = try await fixture()
        let panel = try PanelFixture(store: store, bridge: bridge, displayTitles: .renderer)
        do {
            try bridge.installProjects(in: panel.library)
            bridge.draftProperties = ["a": PanelPropertyContext.properties]
            try await store.refreshAllAsync()
            let controller = panel.controller
            controller.setPropertyText("unfinished", property: "note", in: "a")
            let slot = BridgeStore.activationSlot(displayId: "primary")
            for (id, origin) in [("c", ActivationOrigin.playlist), ("a", .automation)] {
                bridge.beforeApply = { [weak controller] in
                    guard let controller else { return XCTFail("lost the panel during activation") }
                    XCTAssertTrue(controller.isStoreBusy)
                    XCTAssertFalse(controller.isInspectorLocked(for: "a"))
                    XCTAssertEqual(controller.selectedWallpaperID, "a")
                    controller.setPropertyText("still typing \(id)", property: "note", in: "a")
                }
                try await store.commands.run(slot: slot, origin: origin) {
                    XCTAssertFalse(controller.isInspectorLocked(for: "a"), "the queue alone must not end editing")
                    try await store.activateWallpaperAsync(id: id, displayId: "primary", origin: origin)
                }
                XCTAssertEqual(controller.selectedWallpaperID, "a")
                XCTAssertEqual(controller.propertyTextDraft("note", in: "a"), "still typing \(id)")
                XCTAssertEqual(store.shownWallpaperID(on: "primary"), id)
            }
            await store.commands.run {
                XCTAssertTrue(controller.isInspectorLocked(for: "a"), "ordinary edits still serialize")
            }
        } catch {
            await panel.shutdown()
            throw error
        }
        await panel.shutdown()
    }

    func testActivationWaitingForDisplayRefreshCannotFollowThePrimaryRole() async throws {
        for origin: ActivationOrigin in [.user, .playlist] {
            let (store, bridge) = try await fixture()
            let gate = AsyncGate()
            defer { gate.open() }
            bridge.beforeDisplayRefresh = { await gate.wait() }
            let refresh = Task { try await store.refreshDisplaysAsync() }
            await gate.waitUntilWaiting()
            let requested = expectation(description: "Activation starts on the original primary")
            let activation = Task {
                requested.fulfill()
                try await store.activateWallpaperAsync(id: "c", displayId: "primary", origin: origin)
            }
            await fulfillment(of: [requested], timeout: 2)
            bridge.physicalIDs["primary"] = 3
            gate.open()
            try await refresh.value
            do { try await activation.value; XCTFail("The replacement display received the old request") }
            catch WallpaperDisplayLayoutError.changed {}
            XCTAssertTrue(bridge.events.isEmpty)
            XCTAssertEqual(store.appSnapshot.selectedWallpaperId, "a")
        }
    }

    func testAChangedPrimaryCannotTakeAQueuedApplyOrThePreviewTarget() async throws {
        let (store, bridge) = try await fixture()
        let panel = try PanelFixture(store: store, bridge: bridge, displayTitles: .renderer)
        let gate = AsyncGate()
        do {
            try bridge.installProjects(in: panel.library)
            var preview: WallpaperPreviewSession.Selection?
            store.openPreview = { preview = $0 }
            try await panel.controller.previewWallpaper("c")
            let captured = try XCTUnwrap(preview)
            XCTAssertEqual(captured.physicalDisplayID, 1)
            let blocker = Task { await store.commands.run { await gate.wait() } }
            await gate.waitUntilWaiting()
            let apply = Task { try await panel.controller.activate("c") }
            try await panel.waitUntil { store.commands.hasWaiting(slot: BridgeStore.activationSlot(displayId: "primary")) }
            bridge.physicalIDs["primary"] = 3
            try await store.refreshAllAsync()
            gate.open()
            _ = await blocker.value
            do { try await apply.value; XCTFail("Apply crossed onto a different physical display") }
            catch { XCTAssertTrue(error is WallpaperDisplayLayoutError) }
            XCTAssertThrowsError(try store.validateActivationTarget(captured.displayID, expectedPhysicalID: captured.physicalDisplayID))
            XCTAssertEqual(store.appSnapshot.selectedWallpaperId, "a")
            XCTAssertTrue(bridge.events.isEmpty)
        } catch {
            gate.open()
            await panel.shutdown()
            throw error
        }
        await panel.shutdown()
    }
}
