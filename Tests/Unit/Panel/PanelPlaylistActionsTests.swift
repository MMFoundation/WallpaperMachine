import os
import XCTest

@testable import WallpaperMachine

/// The playlist actions of Settings › Displays and the state its Playlist rows read, checked
/// against the stores without a window.
@MainActor
final class PanelPlaylistActionsTests: PanelTestCase {
  /// An independent display, a mirror, and a library of two wallpapers that can play and one that
  /// cannot.
  private func makePanel() throws -> PanelFixture {
    let panel = try makeController()
    panel.store.settingsSnapshot.displays = [
      OrganizationFixtures.display("primary"), OrganizationFixtures.display("mirrored", mode: .mirror),
    ]
    panel.store.librarySnapshot.wallpapers = [
      OrganizationFixtures.wallpaper("a"), OrganizationFixtures.wallpaper("b"),
      OrganizationFixtures.wallpaper("app", supported: false),
    ]
    return panel
  }

  private func minute(_ value: Int) throws -> ClockMinute { try XCTUnwrap(ClockMinute(minutes: value)) }

  func testSettingsReachThePlaylistOfTheNamedDisplay() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    try await controller.editPlaylist(.interval(.preset(60)), display: "primary")
    try await controller.editPlaylist(.dayStart(try minute(390)), display: "primary")
    try await controller.editPlaylist(.dayWallpaper("b"), display: "primary")
    try await controller.editPlaylist(.order(.shuffle))
    try await controller.editPlaylist(.source(.favorites))
    let playlist = panel.playlists.playlist(for: "primary")
    XCTAssertEqual(playlist.mode, .rotate)
    XCTAssertEqual(playlist.interval, 60)
    XCTAssertEqual(playlist.dayStart, 390)
    XCTAssertEqual(playlist.dayWallpaperID, "b")
    XCTAssertEqual(playlist.order, .shuffle, "no display named: the target display")
    XCTAssertEqual(playlist.source, .favorites)
    XCTAssertEqual(controller.playlistState(for: "primary").playlist, playlist)
    try await controller.editPlaylist(.dayWallpaper(nil))
    try await controller.editPlaylist(.nightStart(try minute(1439)))
    XCTAssertNil(panel.playlists.playlist(for: "primary").dayWallpaperID, "nil leaves the day as it is")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").nightStart, 1439)
  }

  /// A day that starts when the night does would never come: the edit is refused and the times
  /// stay as they were.
  func testDayAndNightCannotStartAtTheSameTime() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.dayStart(try minute(420)), display: "primary")
    try await controller.editPlaylist(.nightStart(try minute(1140)), display: "primary")

    do {
      try await controller.editPlaylist(.nightStart(try minute(420)), display: "primary")
      XCTFail("the night cannot start when the day does")
    } catch is WallpaperActionError {}
    do {
      try await controller.editPlaylist(.dayStart(try minute(1140)), display: "primary")
      XCTFail("the day cannot start when the night does")
    } catch is WallpaperActionError {}

    let playlist = panel.playlists.playlist(for: "primary")
    XCTAssertEqual(playlist.dayStart, 420)
    XCTAssertEqual(playlist.nightStart, 1140)
  }

  func testWaitingForVideosIsStoredForTheNamedDisplayAndOffForANewPlaylist() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    XCTAssertFalse(controller.playlistState(for: "primary").playlist.waitsForClipEnd)
    try await controller.editPlaylist(.waitsForClipEnd(true), display: "primary")
    XCTAssertTrue(PlaylistStore(defaults: panel.defaults).playlist(for: "primary").waitsForClipEnd)
    try await controller.editPlaylist(.waitsForClipEnd(false), display: "primary")
    XCTAssertFalse(panel.playlists.playlist(for: "primary").waitsForClipEnd)
  }

  /// While a change that fell due waits for the video on screen, Next change names the latest time
  /// it is made, not the deadline that has passed.
  func testAChangeWaitingForTheVideoSaysWhenItIsMadeAtTheLatest() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    try await controller.editPlaylist(.waitsForClipEnd(true), display: "primary")
    let deadline = Date().addingTimeInterval(-20 * 60)
    let limit = deadline.addingTimeInterval(30 * 60)
    panel.playlists.schedule("primary", at: deadline)
    let onTime = controller.playlistState(for: "primary").nextNote

    panel.playlists.setClipWait(limit, on: "primary")
    let waiting = controller.playlistState(for: "primary")
    let locale = PanelLocale.shared.locale
    XCTAssertEqual(waiting.clipWaitLimit, limit)
    XCTAssertTrue(waiting.nextNote.contains(PlaylistState.changeTime(limit, locale: locale)), waiting.nextNote)
    XCTAssertFalse(
      waiting.nextNote.contains(PlaylistState.changeTime(deadline, locale: locale)), "not the deadline that passed")
    XCTAssertNotEqual(waiting.nextNote, onTime)

    panel.playlists.setClipWait(nil, on: "primary")
    XCTAssertEqual(controller.playlistState(for: "primary").nextNote, onTime, "once the wait is over, the usual note")
  }

  func testATypedIntervalOutsideTheMenuIsKept() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.interval(.custom(45)), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 45)
    XCTAssertEqual(controller.playlistState(for: "primary").interval, .custom(45))
    try await controller.editPlaylist(.interval(.custom(7 * 24 * 60)), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 7 * 24 * 60)
    try await controller.editPlaylist(.interval(.custom(60)), display: "primary")
    XCTAssertEqual(
      controller.playlistState(for: "primary").interval, .preset(60),
      "a typed number equal to a menu time reads as that time again")
  }

  func testChangingWhenVideosFinishIsStoredAndNamesADateOnlyWhenThereIsOne() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    try await controller.editPlaylist(.interval(.clipEnd), display: "primary")
    XCTAssertEqual(PlaylistStore(defaults: panel.defaults).playlist(for: "primary").trigger, .clipEnd)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 30, "kept for wallpapers with no end")
    panel.playlists.schedule("primary", at: nil)
    XCTAssertEqual(
      controller.playlistState(for: "primary").nextNote,
      L("Changes when the video finishes, while wallpapers are playing."))

    // Applied while paused: due at once, but it has no time to name.
    panel.playlists.schedule("primary", at: .distantPast)
    let pending = controller.playlistState(for: "primary")
    XCTAssertEqual(pending.nextNote, L("Changes when the video finishes, while wallpapers are playing."))
    XCTAssertNil(pending.nextChangeText(locale: PanelLocale.shared.locale))

    let next = Date().addingTimeInterval(30 * 60)
    panel.playlists.schedule("primary", at: next)
    let note = controller.playlistState(for: "primary").nextNote
    XCTAssertTrue(note.contains(PlaylistState.changeTime(next, locale: PanelLocale.shared.locale)), note)
  }

  func testTheUnlockTriggerIsStoredAndATimeBringsTheTimerBack() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    XCTAssertEqual(controller.playlistState(for: "primary").interval, .preset(30), "a new playlist rotates every 30 minutes")
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    try await controller.editPlaylist(.interval(.unlock), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").trigger, .unlock)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 30, "the minutes are kept for when a time is chosen again")
    XCTAssertEqual(PlaylistStore(defaults: panel.defaults).playlist(for: "primary").trigger, .unlock)
    XCTAssertEqual(controller.playlistState(for: "primary").interval, .unlock)

    try await controller.editPlaylist(.interval(.preset(60)), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").trigger, .interval, "choosing a time is choosing the timer")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 60)
    XCTAssertEqual(controller.playlistState(for: "primary").interval, .preset(60))
  }

  func testValuesThePanelNeverOffersAreRefusedAndNothingChanges() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let refused: [(PlaylistEdit, String)] = [
      (.interval(.custom(0)), "primary"), (.interval(.custom(7 * 24 * 60 + 1)), "primary"),
      (.interval(.preset(7)), "primary"), (.interval(.custom(-5)), "primary"),
      (.nightWallpaper("app"), "primary"), (.dayWallpaper("missing"), "primary"),
      (.dayWallpaper(""), "primary"),
      (.mode(.rotate), "mirrored"), (.interval(.unlock), "mirrored"), (.mode(.rotate), "gone"),
    ]
    for (edit, display) in refused {
      do {
        try await controller.editPlaylist(edit, display: display)
        XCTFail("accepted \(edit) on \(display)")
      } catch { XCTAssertTrue(error is InvalidControlValue, "\(edit) on \(display)") }
    }
    for edit in [PlaylistEdit.collection(id: "gone"), .source(.collection)] {
      do {
        try await controller.editPlaylist(edit, display: "primary")
        XCTFail("accepted \(edit)")
      } catch {
        XCTAssertEqual(
          error.localizedDescription, String(localized: "This collection no longer exists. Refresh the library and retry."))
      }
    }
    XCTAssertEqual(panel.playlists.playlist(for: "primary"), DisplayPlaylist())
    XCTAssertEqual(panel.playlists.playlist(for: "mirrored"), DisplayPlaylist())
  }

  func testAPlaylistMadeFromWallpapersPlaysAndChangesOnItsDisplays() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let id = try await controller.createPlaylist(with: ["b"])
    let second = try await controller.createPlaylist()
    XCTAssertEqual(controller.playlistPlanRows.map(\.name), [L("New playlist"), "\(L("New playlist")) 2"])
    XCTAssertFalse(controller.isPlaying(id, on: "primary"), "making one starts nothing")
    try await controller.applyPlaylistPlan(id, display: "primary")
    XCTAssertTrue(controller.isPlaying(id, on: "primary"))

    let added = try await controller.addToPlaylist(id, wallpapers: ["a", "b", "a"])
    XCTAssertEqual(added, 1, "only what it did not hold")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["b", "a"], "once each, where it plays")
    try await controller.reorderPlaylist(id, to: ["a", "b"], expected: ["b", "a"])
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["a", "b"])
    do {
      try await controller.reorderPlaylist(id, to: ["b", "a"], expected: ["b", "a"])
      XCTFail("an order read before another change")
    } catch { XCTAssertTrue(error is PlaylistStore.OrderError) }
    do {
      try await controller.addToPlaylist(id, wallpapers: ["missing"])
      XCTFail("a wallpaper that is not installed cannot join")
    } catch {}
    try await controller.editPlaylist(.interval(.preset(60)), display: "primary")
    XCTAssertEqual(panel.playlists.plan(id: id)?.playlist.interval, 60, "Settings edits the same playlist")
    try await controller.removeFromPlaylist(id, wallpapers: ["b"])
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["a"])
    XCTAssertEqual(panel.playlists.plan(id: second)?.playlist.wallpaperIDs, [])

    try await controller.editPlaylist(.mode(.off), display: "primary")
    XCTAssertFalse(controller.isPlaying(id, on: "primary"))
    try await controller.playPlaylist(.list, display: "primary")
    XCTAssertTrue(controller.isPlaying(id, on: "primary"), "Play starts the playlist it was, not a copy")
    try await controller.playPlaylist(.all, display: "primary")
    XCTAssertFalse(controller.isPlaying(id, on: "primary"), "playing a view leaves the playlist")
    XCTAssertEqual(panel.playlists.plan(id: id)?.playlist.source, .list)
  }

  func testChangeNowNeedsARotatingDisplayAndSaysWhy() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    do {
      try await controller.skipPlaylist(display: "primary")
      XCTFail("a display without a scheduler to move it cannot change now")
    } catch {
      XCTAssertEqual(error.localizedDescription, L("This display has no rotating playlist to move along."))
    }
    panel.playlists.update("primary") { $0.mode = .rotate }
    do {
      try await controller.skipPlaylist(display: "primary")
      XCTFail("a rotation the scheduler cannot move")
    } catch {
      XCTAssertEqual(
        error.localizedDescription, L("This display’s playlist has no other wallpaper to change to."))
    }
    var asked: [String] = []
    panel.playlists.skipHandler = { display in
      asked.append(display)
      return true
    }
    try await controller.skipPlaylist(display: "primary")
    try await controller.skipPlaylist()
    XCTAssertEqual(asked, ["primary", "primary"], "the target display is the default")
    do {
      try await controller.skipPlaylist(display: "mirrored")
      XCTFail("a mirror follows its source")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
    XCTAssertEqual(asked.count, 2)
  }

  /// A removal that holds the playlist shows as a paused playlist, and Resume reaches the scheduler
  /// for the display it names.
  func testResumeReachesTheSchedulerAndTheStateReportsTheHold() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    panel.playlists.update("primary") { $0.mode = .rotate }
    XCTAssertFalse(controller.playlistState(for: "primary").isHeld)
    panel.playlists.setHold(.removedWallpaper, on: "primary")
    XCTAssertTrue(controller.playlistState(for: "primary").isHeld)
    XCTAssertTrue(controller.playlistState(for: "primary").showsResume)

    var asked: [String] = []
    panel.playlists.resumeHandler = { asked.append($0) }
    try await controller.resumePlaylist(display: "primary")
    XCTAssertEqual(asked, ["primary"])
    try await controller.resumePlaylist()
    XCTAssertEqual(asked, ["primary", "primary"], "the target display is the default")
    for display in ["mirrored", "gone"] {
      do {
        try await controller.resumePlaylist(display: display)
        XCTFail("resumed \(display)")
      } catch { XCTAssertTrue(error is InvalidControlValue) }
    }
    XCTAssertEqual(asked.count, 2)

    panel.playlists.setHold(nil, on: "primary")
    XCTAssertFalse(controller.playlistState(for: "primary").isHeld)

    panel.playlists.update("primary") { $0.mode = .off }
    panel.playlists.setHold(.removedWallpaper, on: "primary")
    XCTAssertTrue(controller.playlistState(for: "primary").isHeld)
    XCTAssertFalse(controller.playlistState(for: "primary").showsResume, "a playlist that is off waits for nothing")
  }

  func testPauseHoldsAnActivePlaylistOnly() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await controller.pausePlaylist()
    XCTAssertNil(panel.playlists.holds["primary"], "a playlist that is off has nothing to pause")
    panel.playlists.update("primary") { $0.mode = .rotate }
    try await controller.pausePlaylist()
    XCTAssertEqual(panel.playlists.holds["primary"], .userPaused)
    XCTAssertTrue(controller.playlistState(for: "primary").showsResume)
  }

  func testResumingATemporarilyReappliedPlanUpdatesTheInterruptedPauseWithoutPinningItsWallpaper() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let plan = try await panel.controller.createPlaylist(with: ["a", "b"])
    try panel.playlists.applyPlan(plan, to: "primary")
    let current = panel.playlists.playlist(for: "primary")
    try panel.automations.rememberFocus(.init(
      key: "focus", before: .init(playlist: current, wallpaperID: "b", wasUserPaused: true),
      expectedPlaylist: current), on: "primary")
    panel.automations.manualChoice = { _ in XCTFail("Pause and Resume do not pin the wallpaper") }
    panel.playlists.resumeHandler = { panel.playlists.setHold(nil, on: $0) }
    defer { panel.playlists.resumeHandler = nil }
    try await panel.controller.pausePlaylist()
    XCTAssertTrue(panel.automations.focusRestore["primary"]?.expectedUserPause == true)
    let gate = QueueGate()
    let switching = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    try await panel.waitUntil { panel.store.commands.isBusy }
    let resume = Task { try await panel.controller.resumePlaylist() }
    try await panel.waitUntil { panel.store.commands.waiting.count == 1 }
    XCTAssertEqual(panel.playlists.holds["primary"], .userPaused)
    gate.open()
    _ = await switching.value
    try await resume.value
    let restored = try XCTUnwrap(panel.automations.focusRestore["primary"])
    XCTAssertNil(restored.before.wasUserPaused)
    XCTAssertNil(restored.expectedUserPause)
    XCTAssertFalse(restored.preserveWallpaper)
    XCTAssertNil(panel.playlists.holds["primary"])
  }

  func testPauseQueuedForAFormerPrimaryDisplayDoesNotAffectItsReplacement() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    panel.store.settingsSnapshot.displays[0].title = "Main (7 - Primary)"
    panel.playlists.update("primary") { $0.mode = .rotate }
    let gate = QueueGate()
    let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    try await panel.waitUntil { panel.store.commands.isBusy }
    let pause = Task { try await panel.controller.pausePlaylist(display: "primary") }
    try await panel.waitUntil { panel.store.commands.waiting.count == 1 }
    panel.store.settingsSnapshot.displays[0].title = "Main (9 - Primary)"
    gate.open()
    _ = await running.value
    do {
      try await pause.value
      XCTFail("the physical display changed while pause was queued")
    } catch { XCTAssertTrue(error is WallpaperDisplayLayoutError) }
    XCTAssertNil(panel.playlists.holds["primary"])
  }

  func testReorderingUsesExactMembershipAndAnEligibleDisplay() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    panel.playlists.update("primary") {
      $0.source = .list
      $0.wallpaperIDs = ["a", "b"]
    }
    try await controller.reorderPlaylist(["b", "a"], expected: ["a", "b"])
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["b", "a"])
    let refused: [(ids: [String], expected: [String], display: String?)] = [
      (["a", "a"], ["b", "a"], nil), (["a", "b"], ["a", "b"], nil), (["a", "b"], ["b", "a"], "mirrored"),
      (["a", "b", "c"], ["b", "a"], nil), (["a"], ["b", "a"], nil),
    ]
    for value in refused {
      do {
        try await controller.reorderPlaylist(value.ids, expected: value.expected, display: value.display)
        XCTFail("accepted a stale or invalid order \(value)")
      } catch {}
    }
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["b", "a"])
    do {
      try await controller.reorderPlaylist(Array(repeating: "a", count: 10_001), expected: ["b", "a"])
      XCTFail("more than 10,000 ids")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
  }

  /// The Move up and Move down buttons and a drop send the order they started from, and a list that
  /// changed meanwhile is never overwritten by an older view of it.
  func testButtonsAndDragReorderTheListAndRefuseAStaleDrag() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    panel.store.librarySnapshot.wallpapers = ["a", "b", "c", "d"].map { OrganizationFixtures.wallpaper($0) }
    panel.playlists.update("primary") {
      $0.mode = .rotate
      $0.source = .list
      $0.wallpaperIDs = ["a", "b", "c"]
    }
    let installed = Set(panel.store.librarySnapshot.wallpapers.map(\.id))
    func stored() -> [String] { panel.playlists.playlist(for: "primary").wallpaperIDs }
    func move(_ id: String, _ direction: Int) async throws -> Bool {
      let expected = stored()
      guard let ids = PlaylistOrdering.moved(id, by: direction, in: expected, installed: installed) else { return false }
      try await controller.reorderPlaylist(ids, expected: expected)
      return true
    }

    let movedDown = try await move("a", 1)
    XCTAssertTrue(movedDown)
    XCTAssertEqual(stored(), ["b", "a", "c"])
    let movedFurther = try await move("a", 1)
    XCTAssertTrue(movedFurther)
    XCTAssertEqual(stored(), ["b", "c", "a"])
    let movedPastTheEnd = try await move("a", 1)
    XCTAssertFalse(movedPastTheEnd, "the last wallpaper has nowhere to go down")
    let movedBack = try await move("a", -1)
    XCTAssertTrue(movedBack)
    XCTAssertEqual(stored(), ["b", "a", "c"])

    // A drop sends the order the drag started from, with the wallpaper put after the one it landed on.
    let started = stored()
    let dropped = PlaylistOrdering.reordered(started, moving: "b", relativeTo: "c", after: true)
    try await controller.reorderPlaylist(dropped, expected: started)
    XCTAssertEqual(stored(), ["a", "c", "b"])
    XCTAssertEqual(PlaylistStore(defaults: panel.defaults).playlist(for: "primary").wallpaperIDs, ["a", "c", "b"])

    // Another wallpaper joins while a drag is under way: the drop is refused and nothing is lost.
    let draggedFrom = stored()
    panel.playlists.add(["d"], to: "primary")
    let staleDrop = PlaylistOrdering.reordered(draggedFrom, moving: "a", relativeTo: "b", after: true)
    do {
      try await controller.reorderPlaylist(staleDrop, expected: draggedFrom)
      XCTFail("a stale drag overwrote the list")
    } catch {
      XCTAssertEqual(error.localizedDescription, String(localized: "The playlist changed. Refresh it and try reordering again."))
    }
    XCTAssertEqual(stored(), ["a", "c", "b", "d"])
  }

  func testAMoveKeepsTheWallpapersThatLeftTheLibraryInPlaceInBothLists() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    panel.playlists.update("primary") {
      $0.source = .list
      $0.wallpaperIDs = ["a", "gone", "b"]
    }
    let installed = Set(panel.store.librarySnapshot.wallpapers.map(\.id))
    let expected = panel.playlists.playlist(for: "primary").wallpaperIDs
    let ids = try XCTUnwrap(PlaylistOrdering.moved("a", by: 1, in: expected, installed: installed))
    XCTAssertEqual(ids, ["gone", "b", "a"], "the neighbour is the next wallpaper that is still installed")
    try await controller.reorderPlaylist(ids, expected: expected)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").wallpaperIDs, ["gone", "b", "a"])
  }

  func testManualPlaylistEditsWaitForActivationAndKeepEveryField() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    struct Refused: LocalizedError { var errorDescription: String? { "Refused" } }
    controller.errors.report(Refused())
    let gate = QueueGate()
    let activation = Task { @MainActor in
      await panel.store.commands.run(slot: BridgeStore.activationSlot(displayId: "primary")) {
        await gate.wait()
        panel.playlists.update("primary") { $0.mode = .off }
      }
    }
    try await panel.waitUntil { panel.store.commands.isBusy }
    var manual: [String] = []
    panel.automations.manualChoice = { manual.append($0) }
    let first = Task { try await controller.editPlaylist(.mode(.rotate), display: "primary") }
    let second = Task { try await controller.editPlaylist(.interval(.preset(60)), display: "primary") }
    try await panel.waitUntil { panel.store.commands.waiting.count == 2 }
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .off)
    XCTAssertEqual(controller.errors.message, "Refused", "an edit leaves an older banner showing")
    gate.open()
    _ = await activation.value
    try await first.value
    try await second.value
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .rotate)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 60)
    XCTAssertEqual(manual, ["primary", "primary"], "each edit is a manual choice")
  }

  func testOverlappingSmartEditsKeepEachOthersFieldsAndRefuseAChangedSource() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let plan = try await controller.createPlaylist()
    try await controller.editPlaylist(plan, by: .source(.smart))
    try await controller.applyPlaylistPlan(plan, display: "primary")
    let gate = QueueGate()
    let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    try await panel.waitUntil { panel.store.commands.isBusy }
    let first = Task { try await controller.editPlaylist(.smartFilter(.favoritesOnly(true)), display: "primary") }
    let second = Task { try await controller.editPlaylist(plan, by: .smartFilter(.toggleType(.video))) }
    let third = Task {
      try await controller.editPlaylist(plan, by: .smartFilter(.tag("Night", excluded: false, add: true)))
    }
    try await panel.waitUntil { panel.store.commands.waiting.count == 3 }
    gate.open()
    _ = await running.value
    try await first.value
    try await second.value
    try await third.value
    let query = SmartPlaylistQuery(requiredTags: ["Night"], types: [.video], favoritesOnly: true)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").smartQuery, query)
    XCTAssertEqual(panel.playlists.plan(id: plan)?.playlist.smartQuery, query)
    try await controller.editPlaylist(plan, by: .source(.all))
    do {
      try await controller.editPlaylist(plan, by: .smartFilter(.minimumRating(4)))
      XCTFail("An old filter control must not switch the new source back to Smart.")
    } catch is InvalidControlValue {}
    XCTAssertEqual(panel.playlists.playlist(for: "primary").source, .all)
  }

  func testAnEditForADeletedPlaylistNeverFallsThroughToTheReplacement() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let original = try await controller.createPlaylist(with: ["a"])
    let replacement = try await controller.createPlaylist(with: ["b"])
    try await controller.applyPlaylistPlan(original, display: "primary")
    let gate = QueueGate()
    let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    try await panel.waitUntil { panel.store.commands.isBusy }
    let edit = Task { try await controller.editPlaylist(.interval(.preset(60)), display: "primary") }
    try await panel.waitUntil { panel.store.commands.waiting.count == 1 }
    try await controller.deletePlaylistPlan(original)
    try panel.playlists.applyPlan(replacement, to: "primary")
    gate.open()
    _ = await running.value
    do {
      try await edit.value
      XCTFail("The original saved playlist was deleted.")
    } catch LibraryOrganizationError.missingPlan {}
    XCTAssertEqual(panel.playlists.playlist(for: "primary").planID, replacement)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").interval, 30)
  }

  func testAnEditQueuedBehindASwitchChangesThePlaylistItWasMadeFor() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let first = try await controller.createPlaylist(with: ["a", "b"])
    let second = try await controller.createPlaylist(with: ["a", "b"])
    try await controller.applyPlaylistPlan(first, display: "primary")
    let gate = QueueGate()
    let running = Task { @MainActor in
      await panel.store.commands.run {
        await gate.wait()
        try? panel.playlists.applyPlan(second, to: "primary")
      }
    }
    try await panel.waitUntil { panel.store.commands.isBusy }
    let edit = Task { try await controller.editPlaylist(.interval(.preset(60)), display: "primary") }
    let order = Task { try await controller.reorderPlaylist(["b", "a"], expected: ["a", "b"], display: "primary") }
    try await panel.waitUntil { panel.store.commands.waiting.count == 2 }
    gate.open()
    _ = await running.value
    try await edit.value
    try await order.value
    XCTAssertEqual(panel.playlists.plan(id: first)?.playlist.interval, 60)
    XCTAssertEqual(panel.playlists.plan(id: first)?.playlist.wallpaperIDs, ["b", "a"])
    XCTAssertEqual(panel.playlists.plan(id: second)?.playlist.interval, 30)
    XCTAssertEqual(panel.playlists.plan(id: second)?.playlist.wallpaperIDs, ["a", "b"])
    XCTAssertTrue(controller.isPlaying(second, on: "primary"))
  }

  /// A stopped display does not show which playlist it remembers.
  func testChoicesOnAStoppedDisplayLeaveItsPlaylistAloneWhereItStillPlays() async throws {
    let panel = try makePanel()
    panel.store.settingsSnapshot.displays.append(OrganizationFixtures.display("secondary"))
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let id = try await controller.createPlaylist(with: ["a", "b"])
    try await controller.applyPlaylistPlan(id, display: "primary")
    try await controller.applyPlaylistPlan(id, display: "secondary")
    let saved = panel.playlists.plan(id: id)?.playlist

    try await controller.editPlaylist(.mode(.off), display: "primary")
    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    XCTAssertTrue(controller.isPlaying(id, on: "primary"), "the mode the playlist has starts it again")

    try await controller.editPlaylist(.mode(.off), display: "primary")
    try await controller.editPlaylist(.mode(.dayNight), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .dayNight)
    XCTAssertNil(panel.playlists.playlist(for: "primary").planID)
    XCTAssertEqual(panel.playlists.plan(id: id)?.playlist, saved)
    XCTAssertTrue(controller.isPlaying(id, on: "secondary"))
    XCTAssertEqual(panel.playlists.playlist(for: "secondary").mode, .rotate)

    try await controller.applyPlaylistPlan(id, display: "primary")
    try await controller.editPlaylist(.mode(.off), display: "primary")
    try await controller.editPlaylist(.order(.shuffle), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").order, .shuffle)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .off, "choosing an order starts nothing")
    XCTAssertEqual(panel.playlists.plan(id: id)?.playlist, saved)

    // With nothing else playing it, the display goes on with the playlist it remembers.
    try await controller.editPlaylist(.mode(.off), display: "secondary")
    try await controller.editPlaylist(.mode(.dayNight), display: "secondary")
    XCTAssertTrue(controller.isPlaying(id, on: "secondary"))
    XCTAssertEqual(panel.playlists.plan(id: id)?.playlist.mode, .dayNight)
  }

  func testPlayStartsADayAndNightPlaylistOnlyWhenItIsTheOneAskedFor() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let id = try await controller.createPlaylist()
    try await controller.editPlaylist(id, by: .mode(.dayNight))
    try await controller.applyPlaylistPlan(id, display: "primary")
    try await controller.editPlaylist(.mode(.off), display: "primary")
    try await controller.startPlaylist(.all, order: .sequential, display: "primary")
    XCTAssertTrue(controller.isPlaying(id, on: "primary"), "Now Playing starts what was stopped")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .dayNight)

    try await controller.editPlaylist(id, by: .source(.all))
    try await controller.playPlaylist(.all, display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").mode, .rotate, "the Library asks for a rotation")
    XCTAssertFalse(controller.isPlaying(id, on: "primary"))
  }

  func testADayAndNightPlaylistCanStartWithNothingToRotateThrough() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let id = try await controller.createPlaylist()
    try await controller.editPlaylist(id, by: .mode(.dayNight))
    try await controller.editPlaylist(id, by: .dayWallpaper("a"))
    try await controller.applyPlaylistPlan(id, display: "primary")
    try await controller.editPlaylist(.mode(.off), display: "primary")
    for wallpaper in ["a", "b"] { panel.metadata.setExcludedFromRotation(true, for: wallpaper) }
    func canStart() -> Bool {
      NowPlayingPlaylistDetails.canStart(.all, for: controller.playlistState(for: "primary"), controller: controller)
    }
    XCTAssertFalse(controller.canPlay(.all))
    XCTAssertTrue(canStart())
    try await controller.editPlaylist(id, by: .mode(.rotate))
    XCTAssertFalse(canStart())
  }

  func testPlayChangesTheWallpaperOfAPlaylistThatWaitsForTheUnlock() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    var skips = 0
    panel.playlists.skipHandler = { _ in skips += 1; return true }
    let id = try await controller.createPlaylist(with: ["a", "b"])
    try await controller.editPlaylist(id, by: .interval(.unlock))
    try await controller.applyPlaylistPlan(id, display: "primary")
    try await controller.playPlaylist(.list, display: "primary")
    XCTAssertEqual(skips, 1)
    XCTAssertTrue(controller.isPlaying(id, on: "primary"))
  }

  func testAnEditQueuedBehindASwitchStopsAtADisplayThatNoLongerHasAPlaylist() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let gate = QueueGate()
    let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
    try await panel.waitUntil { panel.store.commands.isBusy }
    var manual: [String] = []
    panel.automations.manualChoice = { manual.append($0) }
    let edit = Task { try await controller.editPlaylist(.mode(.rotate), display: "primary") }
    try await panel.waitUntil { panel.store.commands.waiting.count == 1 }
    panel.store.settingsSnapshot.displays[0].enabled = false
    gate.open()
    _ = await running.value
    do {
      try await edit.value
      XCTFail("the display stopped being independent while the edit waited")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
    XCTAssertEqual(panel.playlists.playlist(for: "primary"), DisplayPlaylist())
    XCTAssertTrue(manual.isEmpty, "a refused edit is no manual choice")
  }

  func testClearingTheFailuresAllowsTheWallpapersAgain() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let retry = Date(timeIntervalSince1970: 2_000_000_000)
    panel.playlists.recordFailure("b", on: "primary", message: "second", retryAfter: retry)
    panel.playlists.recordFailure("a", on: "primary", message: "first", retryAfter: retry)
    XCTAssertEqual(
      controller.playlistState(for: "primary").skipped,
      [
        .init(id: "a", message: "first", retryAfter: retry), .init(id: "b", message: "second", retryAfter: retry),
      ], "by id")
    try await controller.clearPlaylistFailures()
    XCTAssertTrue(controller.playlistState(for: "primary").skipped.isEmpty)
    do {
      try await controller.clearPlaylistFailures(display: "mirrored")
      XCTFail("a mirror has no rotation to retry")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
  }

  func testHistoryClearForgetsOnlyTheNamedDisplay() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    panel.store.history.recordSwitch(from: "a", to: "b", on: "primary")
    panel.store.history.recordSwitch(from: "b", to: "a", on: "primary")
    panel.store.history.recordSwitch(from: "app", to: "a", on: "secondary")
    try await controller.clearHistory()
    XCTAssertNil(panel.store.history.entries["primary"], "the target display's recent list and back history")
    XCTAssertEqual(
      panel.store.history.recent(on: "secondary", available: ["a", "app"]), ["a", "app"],
      "another display keeps its own")
    do {
      try await controller.clearHistory(display: "mirrored")
      XCTFail("a mirror has no history of its own")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
  }

  func testTheStateCarriesTheSchedulersRunStateAndCountsTheListedWallpapersStillInstalled() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let due = Date(timeIntervalSince1970: 2_000_000_000)
    panel.playlists.update("primary") {
      $0.mode = .rotate
      $0.source = .list
      $0.wallpaperIDs = ["a", "gone", "b"]
    }
    panel.playlists.schedule("primary", at: due)
    let state = controller.playlistState(for: "primary")
    XCTAssertEqual(state.nextChange, due)
    XCTAssertEqual(state.listedCount, 2, "the stored list keeps what left the library; the menu counts what is installed")
    XCTAssertEqual(state.source, .list)
    XCTAssertEqual(state.display, "primary")

    let untouched = controller.playlistState(for: "mirrored")
    XCTAssertEqual(untouched.playlist, DisplayPlaylist(), "a display nobody configured is off")
    XCTAssertNil(untouched.nextChange)
    XCTAssertFalse(untouched.isHeld)
    XCTAssertTrue(untouched.skipped.isEmpty)
  }

  func testTheStateFollowsTheStoreWithoutAnyOtherChange() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    try await panel.start()
    let changes = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = controller.playlistState(for: "primary")
      _ = controller.playlistPlanRows
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    panel.playlists.setHold(.removedWallpaper, on: "primary")
    try await panel.waitUntil { changes.withLock { $0 } == 1 }
    XCTAssertTrue(controller.playlistState(for: "primary").isHeld)
  }

  /// Play turns a part of the library into the display's rotation and changes to it at once; the
  /// display keeps its interval and, unless one is chosen, its order.
  func testPlayRotatesThroughAPartOfTheLibraryAndChangesAtOnce() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let collection = try await controller.createCollection(name: "Night", wallpaperIDs: ["b"])
    var asked: [String] = []
    panel.playlists.skipHandler = { display in
      asked.append(display)
      return true
    }
    try await controller.editPlaylist(.interval(.preset(60)), display: "primary")
    try await controller.editPlaylist(.order(.shuffle), display: "primary")
    panel.playlists.setHold(.removedWallpaper, on: "primary")

    try await controller.playPlaylist(.collection(id: collection.id))
    var playlist = panel.playlists.playlist(for: "primary")
    XCTAssertEqual(playlist.mode, .rotate)
    XCTAssertEqual(playlist.source, .collection)
    XCTAssertEqual(playlist.collectionID, collection.id)
    XCTAssertEqual(playlist.order, .shuffle, "no order chosen: the display's own")
    XCTAssertEqual(playlist.interval, 60)
    XCTAssertEqual(asked, ["primary"], "the target display changes now")

    panel.playlists.setHold(.userPaused, on: "primary")
    try await controller.playPlaylist(.all, order: .sequential, display: "primary")
    playlist = panel.playlists.playlist(for: "primary")
    XCTAssertEqual(playlist.source, .all)
    XCTAssertEqual(playlist.order, .sequential)
    XCTAssertEqual(asked.count, 2)
    XCTAssertFalse(
      controller.playlistState(for: "primary").isHeld,
      "Play lifts an explicit pause even when skip advances to another wallpaper")

    panel.playlists.skipHandler = { _ in false }
    panel.playlists.setHold(.removedWallpaper, on: "primary")
    try await controller.playPlaylist(.collection(id: collection.id))
    XCTAssertEqual(panel.playlists.playlist(for: "primary").source, .collection)
    XCTAssertFalse(
      controller.playlistState(for: "primary").isHeld,
      "a rotation already on its only wallpaper is set, and an emptied display waits no longer")
  }

  func testPlayRefusesWhatHasNothingToPlayAndChangesNothing() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller
    let unplayable = try await controller.createCollection(name: "Apps", wallpaperIDs: ["app"])
    var asked = 0
    panel.playlists.skipHandler = { _ in
      asked += 1
      return true
    }
    for source in [PlaylistSourceChoice.favorites, .list, .collection(id: unplayable.id)] {
      do {
        try await controller.playPlaylist(source, display: "primary")
        XCTFail("played \(source)")
      } catch { XCTAssertTrue(error is WallpaperActionError, "\(source)") }
    }
    for source in [PlaylistSourceChoice.collection(id: "gone"), .missingCollection] {
      do {
        try await controller.playPlaylist(source, display: "primary")
        XCTFail("played \(source)")
      } catch { XCTAssertTrue(error is LibraryOrganizationError, "\(source)") }
    }
    do {
      try await controller.playPlaylist(.all, display: "mirrored")
      XCTFail("a mirror follows its source")
    } catch { XCTAssertTrue(error is InvalidControlValue) }
    XCTAssertEqual(panel.playlists.playlist(for: "primary"), DisplayPlaylist())
    XCTAssertEqual(asked, 0)
    for source in [PlaylistSourceChoice.favorites, .collection(id: unplayable.id), .collection(id: "gone")] {
      XCTAssertFalse(controller.canPlay(source), "the buttons are off for \(source)")
    }
    XCTAssertTrue(controller.canPlay(.all))

    controller.favoriteIDs = ["a"]
    XCTAssertTrue(controller.canPlay(.favorites))
    try await controller.playPlaylist(.favorites, display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").source, .favorites)
    XCTAssertEqual(asked, 1)
  }

  func testSmartPlaylistSkipRecentWeightedShuffleAndSleepTimerActions() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let controller = panel.controller

    try await controller.editPlaylist(.mode(.rotate), display: "primary")
    try await controller.editPlaylist(.order(.shuffle), display: "primary")
    try await controller.editPlaylist(.preferHigherRated(true), display: "primary")
    try await controller.editPlaylist(.skipRecentDays(7), display: "primary")
    XCTAssertTrue(panel.playlists.playlist(for: "primary").preferHigherRated)
    XCTAssertEqual(panel.playlists.playlist(for: "primary").skipRecentDays, 7)

    do {
      try await controller.editPlaylist(.skipRecentDays(99), display: "primary")
      XCTFail("unoffered skipRecentDays must be refused")
    } catch is InvalidControlValue {}

    // Live candidate count reflects user metadata (rating, custom tags, exclusion) in memory.
    try await controller.setWallpaperRating(5, for: "a")
    try await controller.addWallpaperTag("Night", to: "a")
    try await controller.setWallpaperNote("Calm scene", for: "a")
    XCTAssertEqual(controller.wallpaperMetadata(for: "a"), WallpaperMetadata(customTags: ["Night"], rating: 5, note: "Calm scene"))

    let query = SmartPlaylistQuery(requiredTags: ["Night"], minimumRating: 4)
    try await controller.editPlaylist(.smartQuery(query), display: "primary")
    XCTAssertEqual(panel.playlists.playlist(for: "primary").source, .smart)
    try await panel.waitUntil { controller.playlistState(for: "primary").smartCandidateCount == 1 }
    XCTAssertTrue(controller.canPlay(.smart))

    // Excluding "a" drops smart candidate count to 0 and hides it from Random Wallpaper.
    try await controller.setWallpaperExcludedFromRotation(true, for: "a")
    XCTAssertEqual(controller.playlistState(for: "primary").smartCandidateCount, 0)
    XCTAssertFalse(controller.canPlay(.smart))

    // Sleep timer arms and cancels cleanly, refusing unoffered durations.
    XCTAssertNil(controller.sleepTimerEnd)
    try await controller.setSleepTimer(minutes: 30)
    XCTAssertNotNil(controller.sleepTimerEnd)
    try await controller.setSleepTimer(minutes: nil)
    XCTAssertNil(controller.sleepTimerEnd)
    do {
      try await controller.setSleepTimer(minutes: 45)
      XCTFail("unoffered sleep timer preset must be refused")
    } catch is InvalidControlValue {}

    // Deleting a wallpaper forgets its user metadata.
    try await controller.forgetLibraryMetadata(["a"])
    XCTAssertTrue(panel.metadata.metadata(for: "a").isEmpty)
  }

  func testSmartMembersMatchLocalSchedulerInputsOnlyAndWaitForManifestMeasurements() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    let entries = ["703", "704", "image-cloud", "missing", "broken", "excluded"].map {
      OrganizationFixtures.wallpaper($0)
    }
    panel.store.librarySnapshot.wallpapers = entries + [OrganizationFixtures.wallpaper("app", supported: false)]
    for id in ["703", "704", "image-cloud", "broken", "excluded"] {
      let folder = panel.library.appendingPathComponent(id)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let contents = id == "broken" ? "not JSON" : #"{"tags":["Local"],"type":"scene"}"#
      try Data(contents.utf8).write(to: folder.appendingPathComponent("project.json"))
    }
    panel.store.workshopOrigins.setVerifiedForTesting(["703"])
    panel.workshop.updates.rememberDetails(
      WorkshopItem(id: "703", title: "Public", creator: "Creator", summary: "", previewURL: nil,
                   tags: ["Steam only"], size: 0, subscriptions: 0))
    let controller = panel.controller
    for entry in entries {
      try await controller.setWallpaperRating(entry.id == "704" ? 2 : 5, for: entry.id)
      try await controller.addWallpaperTag("Personal", to: entry.id)
    }
    try await controller.setWallpaperExcludedFromRotation(true, for: "excluded")
    panel.playlists.recordFailure("703", on: "primary", message: "Unavailable", retryAfter: .distantFuture)
    var list = DisplayPlaylist()
    list.mode = .rotate
    list.source = .smart
    list.smartQuery = .init(requiredTags: ["Steam only"])
    list.skipRecentDays = 7
    controller.libraryMetrics.invalidate()
    XCTAssertNil(controller.smartPlaylistMemberIDs(for: list))
    XCTAssertEqual(PlaylistState.membershipNote(nil), L("Checking local wallpaper tags…"))
    try await panel.waitUntil { controller.smartCandidateCount(for: list) != nil }
    XCTAssertTrue(controller.libraryRow(id: "703")?.tags.contains("Steam only") == true)
    XCTAssertEqual(controller.smartPlaylistMemberIDs(for: list), [])

    let cache = SmartPlaylistManifestCache(libraryURL: panel.library)
    let ids = entries.map(\.id)
    await cache.refresh(ids: ids)
    let cases: [(SmartPlaylistQuery, [String])] = [
      (.init(requiredTags: ["Steam only"]), []),
      (.init(requiredTags: ["Local", "Personal"], minimumRating: 4), ["703", "image-cloud"]),
      (.init(requiredTags: ["Personal"], excludedTags: ["Local"]), ["missing", "broken"]),
      (.init(requiredTags: ["Local"], types: [.still]), ["image-cloud"]),
      (.init(requiredTags: ["Personal"], minimumRating: 5), ["703", "image-cloud", "missing", "broken"]),
    ]
    for (query, expected) in cases {
      list.smartQuery = query
      let facts = Dictionary(uniqueKeysWithValues: entries.map { entry in
        (entry.id, SmartWallpaperFacts.local(
          id: entry.id, kind: entry.kind, query: query, manifestTags: cache.cachedTags(for: entry.id), energy: nil))
      })
      let scheduled = PlaylistPlanner.candidates(
        for: list, library: ids, favorites: [], collectionIDs: [], metadata: panel.metadata.entries, facts: facts)
      XCTAssertEqual(scheduled, expected)
      XCTAssertEqual(controller.smartPlaylistMemberIDs(for: list), scheduled)
    }
    panel.store.appSnapshot.allHeldWallpaperIds = ["703"]
    XCTAssertEqual(controller.smartPlaylistMemberIDs(for: list), ["image-cloud", "missing", "broken"])
  }

  func testSharedPlaylistNoticeReflectsOnlyOtherDisplaysThatStillPlayThePlan() async throws {
    let panel = try makePanel()
    defer { Task { await panel.shutdown() } }
    panel.store.settingsSnapshot.displays.append(OrganizationFixtures.display("other"))
    let controller = panel.controller
    let id = try await controller.createPlaylist(with: ["a", "b"])
    try await controller.renamePlaylistPlan(id, to: "Evening")
    try await controller.applyPlaylistPlan(id, display: "primary")
    XCTAssertNil(controller.sharedPlaylistNotice(for: "primary"))
    try await controller.applyPlaylistPlan(id, display: "other")
    try await controller.pausePlaylist(display: "other")
    XCTAssertTrue(controller.sharedPlaylistNotice(for: "primary")?.contains("Evening") == true)
    XCTAssertEqual(controller.sharedPlaylistNotice(for: "other"), controller.sharedPlaylistNotice(for: "primary"))
    try await controller.editPlaylist(.mode(.off), display: "other")
    XCTAssertNil(controller.sharedPlaylistNotice(for: "primary"))
    XCTAssertNil(controller.sharedPlaylistNotice(for: "other"))
  }

}
