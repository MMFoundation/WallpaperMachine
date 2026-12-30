import AppKit
import XCTest

@testable import WallpaperMachine

/// The Library's three views share their result order and actions. These tests use temporary
/// projects, a recording confirmation service and a simulated display bridge only.
@MainActor
final class LibraryWorkflowTests: PanelTestCase {
  func testResultPositionsAndHiddenChecksTrackLiveCollectionSearchAndSorting() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    let model = panel.controller.library
    panel.store.librarySnapshot.wallpapers = ["A", "B", "C"].map { OrganizationFixtures.wallpaper($0) }
    let collection = try panel.collections.create(name: "Night", wallpaperIDs: ["A", "B"])
    model.setText("NIGHT")
    model.selectAllVisible()
    XCTAssertEqual(model.gridIndex(), ["A": 0, "B": 1])
    try panel.collections.remove(["A"], from: collection.id)
    try panel.collections.add(["C"], to: collection.id)
    XCTAssertEqual(model.gridIndex(), ["B": 0, "C": 1])
    XCTAssertEqual(model.hiddenCount(among: model.selectedIDs), 1)
    model.toggleSortDirection()
    XCTAssertEqual(model.gridIndex(), ["C": 0, "B": 1])
    try panel.collections.rename(collection.id, name: "Day")
    XCTAssertTrue(model.gridIndex().isEmpty)
    XCTAssertEqual(model.hiddenCount(among: model.selectedIDs), 2)
    model.clearSearch()
    model.show(.collection(collection.id))
    XCTAssertEqual(model.gridIndex(), ["C": 0, "B": 1])
    try panel.collections.delete(collection.id)
    XCTAssertEqual(model.gridIndex(), ["C": 0, "B": 1, "A": 2])
  }

  func testDeleteNeverFallsBackToFocusWhileVanishedChecksAwaitPruning() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    let model = panel.controller.library
    panel.store.librarySnapshot.wallpapers = ["A", "B"].map { OrganizationFixtures.wallpaper($0) }
    model.focusChanged("A", isFocused: true, byKeyboard: true)
    model.toggleChecked("B")
    panel.store.librarySnapshot.wallpapers.removeAll { $0.id == "B" }
    XCTAssertTrue(model.selectedIDs.isEmpty)
    XCTAssertFalse(model.deleteSelectionOrFocused())
    try await panel.quiet()
    XCTAssertTrue(panel.dialogs.confirmations.isEmpty)
    XCTAssertEqual(model.focusedID, "A")
  }

  func testConfirmationCountsHiddenItemsAtPresentationForTheOriginalBatch() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try panel.installLibrary(["A", "B", "C"].map { LibrarySpec($0, $0, preview: .none) })
    try await panel.loadLibrary()
    let model = panel.controller.library
    model.selectAllVisible()
    let request = try XCTUnwrap(model.trashSelection())
    model.setText("B")
    model.keepVisibleSelection()
    await request.value
    let confirmation = try XCTUnwrap(panel.dialogs.confirmations.last)
    XCTAssertTrue(confirmation.detail.contains(L("\(3) selected, \(2) hidden")))
    XCTAssertEqual(model.selectedIDs, ["B"])
    XCTAssertEqual(panel.controller.libraryRows.count, 3)
  }

  func testHiddenChecksAreDisclosedForBothRemovalModesAndCanBeKeptVisibleOnly() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    let model = panel.controller.library
    panel.show()
    try panel.installLibrary((0..<8).map { LibrarySpec("w\($0)", $0 < 3 ? "Result \($0)" : "Other \($0)", preview: .none) })
    try await panel.loadLibrary()
    let clock = ManualSleeper()
    model.sleep = clock.closure
    var spoken: [String] = []
    model.announce = { spoken.append($0) }
    model.selectAllVisible()
    model.setText("Result")
    model.setViewMode(.displays)
    model.summaryChanged()
    let summary = L("\(8) selected, \(5) hidden")
    XCTAssertEqual(model.summary, summary)
    try await panel.waitUntil { clock.pendingCount == 1 }
    clock.fireAll()
    try await panel.waitUntil { !spoken.isEmpty }
    XCTAssertEqual(spoken, [summary])
    for permanently in [false, true] {
      try await panel.controller.setSwitch(.permanentlyDeleteWallpapers, to: permanently)
      await model.trashSelection()?.value
      let confirmation = try XCTUnwrap(panel.dialogs.confirmations.last)
      XCTAssertTrue(confirmation.detail.contains(summary))
      XCTAssertEqual(confirmation.button, permanently ? L("Delete Permanently") : L("Move to Trash"))
      XCTAssertEqual(model.selectedIDs.count, 8, "Cancel preserves the selection")
      XCTAssertEqual(panel.controller.libraryRows.count, 8)
    }
    model.keepVisibleSelection()
    XCTAssertEqual(model.selectedIDs, model.visibleIDs)
    XCTAssertEqual(model.summary, L("\(3) selected"))
    model.setText("no matches")
    XCTAssertEqual(model.summary, L("\(3) selected, \(3) hidden"))
    model.keepVisibleSelection()
    XCTAssertTrue(model.selectedIDs.isEmpty)
  }

  func testShiftAfterFilteringStartsFromCurrentTicksAndKeepsHiddenChecks() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    panel.store.librarySnapshot.wallpapers = ["A", "B", "C", "D"].map { OrganizationFixtures.wallpaper($0) }
    let model = panel.controller.library
    model.extendSelectionByKeyboard(from: "A", to: "C")
    XCTAssertEqual(model.selectedIDs, ["A", "B", "C"])
    panel.controller.favoriteIDs = ["A", "C", "D"]
    model.show(.favorites)
    model.extendSelectionByKeyboard(from: "C", to: "D")
    XCTAssertEqual(model.selectedIDs, ["A", "B", "C", "D"])
    XCTAssertEqual(model.hiddenCount(among: model.selectedIDs), 1)
    model.setViewMode(.preview)
    XCTAssertNil(model.keyboardRange)
    XCTAssertEqual(model.selectedIDs, ["A", "B", "C", "D"])
  }

  func testOnlyConsecutivePlainClicksInTheSameViewApply() async throws {
    try await withApplyingPanel { panel, bridge, _ in
      let model = panel.controller.library
      var now = Date(timeIntervalSince1970: 1_000)
      model.clock = { now }
      model.doubleClickInterval = { 0.5 }
      for modifier in [NSEvent.ModifierFlags.command, .control, .shift] {
        now.addTimeInterval(1)
        model.tileClicked("c", modifiers: modifier)
        now.addTimeInterval(0.1)
        model.tileClicked("c", modifiers: [])
        try await panel.quiet()
        XCTAssertTrue(bridge.applications.isEmpty)
        model.clearSelection()
      }
      model.swallowsClick = true
      model.tileClicked("c", modifiers: [])
      now.addTimeInterval(0.1)
      model.tileClicked("c", modifiers: [])
      try await panel.quiet()
      XCTAssertTrue(bridge.applications.isEmpty)
      model.setViewMode(.preview)
      now.addTimeInterval(0.1)
      model.tileClicked("c", modifiers: [])
      try await panel.quiet()
      XCTAssertTrue(bridge.applications.isEmpty)
      now.addTimeInterval(0.1)
      model.tileClicked("c", modifiers: [])
      try await panel.waitUntil { bridge.applications.count == 1 }
      XCTAssertEqual(bridge.assignments["primary"], "c")
    }
  }

  func testPendingAndUnreadableManifestsCannotEraseRestoredTagsOrNewChoices() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    panel.navigation.viewState = PanelViewState(installed: .init(tags: ["Nature", "Unknown", "Missing"]))
    try panel.installLibrary([LibrarySpec("local", tags: ["Nature"], preview: .none)])
    try await panel.loadLibrary()
    let model = panel.controller.library
    panel.controller.libraryMetrics.invalidate()
    // No suspension between starting the cold walk and the first pruning attempt.
    model.dropStaleRestoredTags()
    XCTAssertEqual(model.filter.requiredTags, ["Nature", "Unknown", "Missing"])
    model.setRequired("Unknown", false)
    model.setRequired("Unknown", true)
    try await panel.settleLibrary()
    model.dropStaleRestoredTags()
    XCTAssertEqual(model.filter.requiredTags, ["Nature", "Unknown"])
    let reopened = panel.buildController()
    let second = reopened.library
    try Data("broken".utf8).write(to: panel.library.appendingPathComponent("local/project.json"))
    reopened.libraryMetrics.invalidate()
    _ = reopened.libraryRows
    try await panel.waitUntil { reopened.libraryMetrics.measured["local"]?.manifestReadable == false }
    second.dropStaleRestoredTags()
    XCTAssertEqual(second.filter.requiredTags, ["Nature", "Unknown"], "no evidence of absence")
  }

  func testMixedInspectorAndSidebarConditionsNeverContradictOneAnother() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    panel.navigation.viewState = PanelViewState(installed: .init(
      tags: ["APPROVED", "Nature"], excludedTags: ["Approved", "Web"]))
    let model = panel.controller.library
    XCTAssertEqual(model.filter.requiredTags, ["Nature"])
    XCTAssertEqual(model.filter.excludedTags, ["Approved", "Web"])
    model.setRequired("aPprOved", true)
    XCTAssertEqual(model.filter.requiredTags, ["Nature", "Approved"])
    XCTAssertEqual(model.filter.excludedTags, ["Web"])
    model.toggleTagFromInspector("approved", exclude: true)
    XCTAssertEqual(model.filter.requiredTags, ["Nature"])
    XCTAssertEqual(model.chipSelection("Approved"), .excluded)
    model.setRequired("Approved", true)
    XCTAssertEqual(model.chipSelection("APPROVED"), .required)
    model.toggleTagFromInspector("everyone", exclude: false)
    model.setIncluded("EVERYONE", false)
    XCTAssertEqual(model.chipSelection("Everyone"), .excluded)
    model.setIncluded("everyone", true)
    XCTAssertEqual(model.chipSelection("Everyone"), .plain)
    XCTAssertEqual(model.filter.excludedTags, ["Web"])
  }

  func testViewsAndTargetChangesPreserveTheEditorThroughAutomaticPlayback() async throws {
    try await withApplyingPanel { panel, bridge, _ in
      let controller = panel.controller
      let model = controller.library
      try await controller.select("c")
      model.focusChanged("a", isFocused: true, byKeyboard: true)
      model.toggleChecked("b")
      let key = WallpaperEditorState.FieldKey(wallpaperID: "c", fieldID: "primary")
      panel.store.editorState.setScalingText("1.25", key: key, locale: Locale(identifier: "en_US"))
      let results = model.visibleIDs
      XCTAssertEqual(model.viewMode, .gallery)
      model.setViewMode(.preview)
      XCTAssertEqual(model.pendingAnchorID, "a")
      model.setViewMode(.displays)
      await controller.shell.setTarget("secondary").value
      XCTAssertEqual(controller.targetDisplayID, "secondary")
      XCTAssertEqual(bridge.assignments, ["primary": "a", "secondary": "b"])
      XCTAssertTrue(bridge.applications.isEmpty)
      for id in ["b", "c", "c"] {
        try await panel.store.activateWallpaperAsync(id: id, displayId: "primary", origin: .playlist)
        XCTAssertEqual(bridge.assignments["primary"], id)
        XCTAssertEqual(controller.selectedWallpaperID, "c")
        XCTAssertEqual(model.focusedID, "a")
        XCTAssertEqual(model.selectedIDs, ["b"])
        XCTAssertEqual(model.visibleIDs, results)
        XCTAssertEqual(panel.store.editorState.scalingDrafts[key]?.value, 1.25)
        XCTAssertEqual(controller.targetDisplayID, "secondary")
      }
      XCTAssertEqual(panel.buildController().library.viewMode, .displays)
    }
  }

  func testReversingBeforeAQueuedInspectionStartsKeepsTheLastWallpaperRequested() async throws {
    try await withApplyingPanel { panel, bridge, _ in
      let model = panel.controller.library
      model.setViewMode(.preview)
      let gate = AsyncGate()
      let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
      await gate.waitUntilWaiting()
      let first = model.select("b")
      let second = model.select("c")
      let last = model.select("b")
      gate.open()
      _ = await running.value
      await first.value
      await second.value
      await last.value
      XCTAssertEqual(panel.controller.selectedWallpaperID, "b")
      XCTAssertTrue(bridge.applications.isEmpty)
    }
  }

  func testPersonalSearchInEveryViewCreatesExactlyTheOrderedResultsWithoutStartingPlayback() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let model = controller.library
      try panel.installLibrary([
        LibrarySpec("mist", "Valley Mist", preview: .none),
        LibrarySpec("tide", "Low Tide", preview: .none),
        LibrarySpec("blue", "Blue Hour", preview: .none),
        LibrarySpec("123456789", "Clouds", preview: .none),
      ])
      panel.store.appSnapshot.selectedWallpaperId = "blue"
      panel.configureDisplays()
      try await panel.loadLibrary()
      try await panel.settleLibrary()
      let assignments = panel.store.monitorInformationSnapshot.rows
      let initialBuilds = controller.libraryRowsCache.rebuilds
      for id in ["mist", "tide", "blue"] {
        try await controller.addWallpaperTag("Focus", to: id)
        try await controller.setWallpaperRating(id == "blue" ? 4 : 5, for: id)
      }
      try await controller.addWallpaperTag("Rain", to: "mist")
      try await controller.setWallpaperNote("Ｒａｉｎ in the afternoon", for: "tide")
      try await controller.setWallpaperNote("rain 123456789", for: "blue")
      try await controller.addWallpaperTag("Favorite", to: "blue")
      model.setPersonalTag("favorite", true)
      XCTAssertEqual(model.visibleIDs, ["blue"])
      XCTAssertEqual(model.scope, .all)
      model.clearFilters()
      model.setText("123456789")
      XCTAssertEqual(model.visibleIDs, ["123456789"], "a note mentioning an installed ID is not an item match")
      model.setText("rain")
      model.setPersonalTag("focus", true)
      model.setMinimumRating(5)
      model.toggleChecked("blue")
      XCTAssertEqual(model.narrowingFilterCount, 2)
      for mode in LibraryViewMode.allCases {
        model.setViewMode(mode)
        XCTAssertEqual(model.visibleIDs, ["tide", "mist"])
        XCTAssertTrue(model.inspectedOutsideResults)
        XCTAssertEqual(model.selectedIDs, ["blue"])
      }
      XCTAssertEqual(controller.libraryRowsCache.rebuilds, initialBuilds)
      try await controller.setWallpaperNote(nil, for: "tide")
      XCTAssertEqual(model.visibleIDs, ["mist"])
      try await controller.setWallpaperNote("rain", for: "tide")
      XCTAssertEqual(model.visibleIDs, ["tide", "mist"])
      XCTAssertTrue(model.revealInGallery(["blue", "missing"]))
      XCTAssertEqual(model.visibleIDs, ["blue"])
      XCTAssertEqual(model.viewMode, .gallery)
      model.returnToResults()
      XCTAssertEqual(model.viewMode, .displays)
      XCTAssertEqual(model.visibleIDs, ["tide", "mist"])
      let restored = panel.buildController().library
      XCTAssertEqual(restored.filter, model.filter)
      await model.makePlaylistFromResults()?.value
      let plan = try XCTUnwrap(panel.playlists.plans.first)
      XCTAssertEqual(plan.playlist.source, .list)
      XCTAssertEqual(plan.playlist.wallpaperIDs, ["tide", "mist"])
      XCTAssertEqual(controller.playlistsPage.renamingID, plan.id)
      XCTAssertEqual(controller.shell.selection, .playlists)
      XCTAssertEqual(panel.store.monitorInformationSnapshot.rows, assignments)
      XCTAssertFalse(controller.isPlaying(plan.id, on: "primary"))
      XCTAssertEqual(controller.selectedWallpaperID, "blue")
      model.setText("never matches")
      XCTAssertNil(model.makePlaylistFromResults())
      XCTAssertEqual(panel.playlists.plans.count, 1)
    }
  }

  func testAQueuedResultPlaylistRejectsVanishedItemsAndOversizedBatchesAtomically() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    let model = panel.controller.library
    panel.store.librarySnapshot.wallpapers = ["a", "b"].map { OrganizationFixtures.wallpaper($0) }
    let gate = AsyncGate()
    let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    await gate.waitUntilWaiting()
    let pending = model.makePlaylistFromResults()
    panel.store.librarySnapshot.wallpapers.removeAll { $0.id == "b" }
    gate.open()
    _ = await running.value
    await pending?.value
    XCTAssertTrue(panel.playlists.plans.isEmpty)
    panel.store.librarySnapshot.wallpapers = (0...PanelController.batchLimit).map {
      OrganizationFixtures.wallpaper("row-\($0)")
    }
    await model.makePlaylistFromResults()?.value
    XCTAssertTrue(panel.playlists.plans.isEmpty)
    panel.store.librarySnapshot.wallpapers.removeLast()
    await model.makePlaylistFromResults()?.value
    XCTAssertEqual(panel.playlists.plans.first?.playlist.wallpaperIDs.count, PanelController.batchLimit)
  }
}
