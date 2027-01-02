import XCTest
@testable import WallpaperMachine

@MainActor
final class AppAutomationTests: XCTestCase {
    /// Both displays show b while the inspector is on a. The old mirror settings
    /// deliberately disagree with b's independent sound settings on each screen.
    private func muteFixture() async throws -> (BridgeStore, LayoutSnapshotBridge) {
        let displays = DisplayTransferTestBridge(noPointer: .init())
        displays.physicalIDs = ["primary": 1, "secondary": 2]
        displays.assignments = ["primary": "b", "secondary": "b"]
        var bundle = displays.currentBundle
        bundle.settings.displays[0].muted = false
        bundle.settings.displays[1].muted = true
        var options = try await displays.wallpaperOptionsSnapshot(wallpaperId: "b")
        options.displayConfigurations[0].muted = true
        options.displayConfigurations[1].muted = false
        let bridge = LayoutSnapshotBridge(noPointer: .init())
        bridge.snapshot = bundle
        bridge.options["b"] = options
        let store = BridgeStore(bridge: bridge)
        try await store.refreshAllAsync()
        return (store, bridge)
    }

    func testCurrentMuteFollowsTheShownWallpaperOnEachScreenAndGlobalSuppression() async throws {
        let (store, bridge) = try await muteFixture()
        let primary = try await AppAutomation.isMuted(on: "primary", store: store) { false }
        let secondary = try await AppAutomation.isMuted(on: "secondary", store: store) { false }
        let suppressed = try await AppAutomation.isMuted(on: "secondary", store: store) { true }
        XCTAssertTrue(primary)
        XCTAssertFalse(secondary)
        XCTAssertTrue(suppressed)
        XCTAssertEqual(bridge.optionRequests, ["b", "b"])
        XCTAssertEqual(store.wallpaperOptionsSnapshot?.wallpaperId, "a")

        store.monitorInformationSnapshot.rows[1].wallpaperId = "missing"
        let missing = try await AppAutomation.isMuted(on: "secondary", store: store) { false }
        XCTAssertFalse(missing)
        XCTAssertEqual(bridge.optionRequests, ["b", "b"], "A missing project still has a readable status")
    }

    func testCurrentMuteRejectsAReplacedScreenOrWallpaperDuringTheRead() async throws {
        for movePrimary in [true, false] {
            let (store, bridge) = try await muteFixture()
            let options = try XCTUnwrap(bridge.options["b"])
            bridge.holdOptions = true
            let request = Task { try await AppAutomation.isMuted(on: "primary", store: store) { false } }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while bridge.pendingOptions.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
            guard !bridge.pendingOptions.isEmpty else { return XCTFail("Missing options read") }
            if movePrimary { store.settingsSnapshot.displays[0].title = "primary (3 - Primary)" }
            else { store.monitorInformationSnapshot.rows[0].wallpaperId = "c" }
            bridge.finishOption(options)
            do {
                _ = try await request.value
                XCTFail("The shortcut received the previous display's sound setting")
            } catch is WallpaperActionError {}
        }
    }

    func testExplicitShortcutAndURLPlaybackCommandsKeepTheirIntentUntilExecution() async throws {
        let shared = AppAutomation.shared
        let old = shared.handler
        defer { shared.handler = old }
        var received: [AutomationCommand] = []
        shared.handler = { received.append($0) }
        _ = try await PauseWallpapersIntent().perform()
        _ = try await ResumeWallpapersIntent().perform()
        _ = try await ToggleWallpaperPlaybackIntent().perform()
        for name in ["pause", "play", "toggle"] {
            let url = try XCTUnwrap(URL(string: "wallpapermachine://\(name)"))
            try await shared.perform(XCTUnwrap(AutomationCommand(url: url)))
        }
        XCTAssertEqual(received, [.pause, .play, .togglePlayback, .pause, .play, .togglePlayback])
    }

    func testPlaylistAndPresetCatalogsFollowCurrentSavedRecords() async throws {
        let automation = AppAutomation(wait: .milliseconds(30), poll: .milliseconds(5))
        automation.handler = { _ in }
        var plans = [(id: "p", title: "Calm")]
        automation.playlistPlans = { plans }
        automation.displayLayouts = { [(id: "desk", title: "Work")] }
        automation.propertyPresets = { [(id: "look", title: "Evening", wallpaper: "Ocean")] }
        let first = await automation.availablePlaylistPlans()
        XCTAssertEqual(first.map(\.id), ["p"])
        plans = []
        let second = await automation.availablePlaylistPlans()
        XCTAssertTrue(second.isEmpty)
        let presets = await automation.availablePropertyPresets()
        XCTAssertEqual(presets.first?.wallpaper, "Ocean")
        let layouts = await automation.availableDisplayLayouts()
        XCTAssertEqual(layouts.first?.id, "desk")
    }
    func testDelegateRejectsCommandsUntilItsStoreIsReady() async {
        let delegate = AppDelegate()
        let commands: [AutomationCommand] = [
            .pause, .next(display: nil), .applyPlaylist(planID: "plan", display: nil),
            .setVolume(.nan, displayID: nil), .applyEverywhere(wallpaperID: "missing"),
        ]
        for command in commands {
            do {
                try await delegate.performAutomation(command)
                XCTFail("Unexpected dispatch before startup")
            } catch {
                XCTAssertEqual(error as? AutomationError, .notReady)
            }
        }
        XCTAssertFalse(delegate.playbackSnapshotCurrent)
    }

    func testACommandWaitsForTheAppToBeReady() async throws {
        let automation = AppAutomation(wait: .seconds(5), poll: .milliseconds(5))
        var received: [AutomationCommand] = []
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(30))
            automation.handler = { received.append($0) }
        }
        try await automation.perform(.pause)
        XCTAssertEqual(received, [.pause])
    }

    func testACommandThatOutwaitsTheStartSaysSo() async {
        let automation = AppAutomation(wait: .milliseconds(30), poll: .milliseconds(5))
        do {
            try await automation.perform(.play)
            XCTFail("no handler ever arrived")
        } catch {
            XCTAssertEqual(error as? AutomationError, .notReady)
        }
    }

    func testTheHandlersFailureReachesTheCaller() async {
        let automation = AppAutomation(wait: .milliseconds(30), poll: .milliseconds(5))
        automation.handler = { _ in throw AutomationError(message: "no such wallpaper") }
        do {
            try await automation.perform(.apply(wallpaperID: "gone", display: nil))
            XCTFail("the failure must not be swallowed")
        } catch {
            XCTAssertEqual((error as? AutomationError)?.message, "no such wallpaper")
        }
    }

    func testQueryAndFindWallpapersFiltersWorkAcrossAllAttributes() {
        let catalog = [
            AppAutomation.WallpaperInfo(
                id: "w1", title: "Aurora Night", kind: .scene, isFavorite: true,
                collectionIDs: ["c-nature"], collectionNames: ["Nature"]),
            AppAutomation.WallpaperInfo(
                id: "w2", title: "Neon Rain", kind: .video, isFavorite: false,
                collectionIDs: ["c-city"], collectionNames: ["City"]),
            AppAutomation.WallpaperInfo(
                id: "w3", title: "Ocean Clock", kind: .web, isFavorite: true,
                collectionIDs: ["c-nature", "c-minimal"], collectionNames: ["Nature", "Minimal"]),
        ]

        XCTAssertEqual(
            FindWallpapersIntent.filter(catalog, name: "aurora", kind: nil, favoritesOnly: false, collectionID: nil).map(\.id),
            ["w1"])
        XCTAssertEqual(
            FindWallpapersIntent.filter(catalog, name: nil, kind: .video, favoritesOnly: false, collectionID: nil).map(\.id),
            ["w2"])
        XCTAssertEqual(
            FindWallpapersIntent.filter(catalog, name: nil, kind: nil, favoritesOnly: true, collectionID: "c-nature").map(\.id),
            ["w1", "w3"])
        XCTAssertEqual(
            FindWallpapersIntent.filter(catalog, name: "clock", kind: .web, favoritesOnly: true, collectionID: "c-minimal").map(\.id),
            ["w3"])

        let entities = catalog.map(WallpaperEntity.init)
        let andMatches = WallpaperQuery.apply(
            comparators: [.isFavoriteEquals(true), .collectionContains("nature")],
            mode: .and,
            sortedBy: [],
            limit: nil,
            to: entities)
        XCTAssertEqual(andMatches.map(\.id), ["w1", "w3"])

        let orMatches = WallpaperQuery.apply(
            comparators: [.kindEquals(.video), .titleEquals("aurora night")],
            mode: .or,
            sortedBy: [],
            limit: 1,
            to: entities)
        XCTAssertEqual(orMatches.map(\.id), ["w1"])
    }

    func testNewQueryAndActionIntentsRouteThroughAppAutomation() async throws {
        let shared = AppAutomation.shared
        let savedHandler = shared.handler
        let savedCatalog = shared.wallpaperCatalog
        let savedCollections = shared.collections
        let savedStatus = shared.currentStatus
        defer {
            shared.handler = savedHandler
            shared.wallpaperCatalog = savedCatalog
            shared.collections = savedCollections
            shared.currentStatus = savedStatus
        }

        var commands: [AutomationCommand] = []
        shared.handler = { commands.append($0) }
        shared.wallpaperCatalog = {
            [
                AppAutomation.WallpaperInfo(
                    id: "w1", title: "Aurora", kind: .scene, isFavorite: true,
                    collectionIDs: ["col-1"], collectionNames: ["Calm"]),
            ]
        }
        shared.collections = { [(id: "col-1", name: "Calm")] }
        shared.currentStatus = { displayID in
            AppAutomation.CurrentWallpaperStatus(
                displayID: displayID ?? "primary",
                displayTitle: "Main Display",
                wallpaperID: "w1",
                wallpaperTitle: "Aurora",
                wallpaperKind: .scene,
                isFavorite: true,
                isPlaying: true,
                isMuted: false,
                isPresentationMode: false,
                playbackStatus: "Playing on this display")
        }

        let currentIntent = GetCurrentWallpaperIntent()
        let currentResult = try await currentIntent.perform()
        let currentEntity = try XCTUnwrap(currentResult.value)
        XCTAssertEqual(currentEntity.displayID, "primary")
        XCTAssertEqual(currentEntity.wallpaperID, "w1")
        XCTAssertEqual(currentEntity.wallpaperTitle, "Aurora")
        XCTAssertTrue(currentEntity.isPlaying)
        XCTAssertEqual(currentEntity.playbackStatus, "Playing on this display")
        XCTAssertFalse(currentEntity.isMuted)
        XCTAssertTrue(currentEntity.isFavorite)

        let findIntent = FindWallpapersIntent()
        findIntent.favoritesOnly = true
        findIntent.collection = WallpaperCollectionEntity(id: "col-1", name: "Calm")
        let foundResult = try await findIntent.perform()
        XCTAssertEqual(foundResult.value?.map(\.id), ["w1"])

        let randomIntent = RandomWallpaperIntent()
        randomIntent.source = .favorites
        randomIntent.collection = WallpaperCollectionEntity(id: "col-1", name: "Calm")
        _ = try await randomIntent.perform()

        let favoriteIntent = ToggleFavoriteWallpaperIntent()
        favoriteIntent.wallpaper = WallpaperEntity(id: "w1", title: "Aurora")
        _ = try await favoriteIntent.perform()

        let volumeIntent = SetWallpaperVolumeIntent()
        volumeIntent.volume = 50
        _ = try await volumeIntent.perform()

        let badVolume = SetWallpaperVolumeIntent()
        badVolume.volume = 150
        do {
            _ = try await badVolume.perform()
            XCTFail("volume outside 0...100 must be refused")
        } catch is AutomationError {}

        _ = try await ToggleDesktopWidgetsIntent().perform()
        _ = try await ToggleDesktopIconsIntent().perform()
        _ = try await TogglePresentationModeIntent().perform()

        XCTAssertEqual(commands, [
            .random(display: nil, pool: .favorites, collection: "col-1"),
            .toggleFavorite(wallpaperID: "w1", display: nil),
            .setVolume(0.5, displayID: nil),
            .toggleDesktopWidgets,
            .toggleDesktopIcons,
            .togglePresentationMode,
        ])
    }
}
