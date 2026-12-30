import AppKit
import Observation
import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class LibraryCollectionTests: PanelTestCase {
  private final class ChangeFlag: @unchecked Sendable {
    var changed = false
  }

  func testReconfiguringATileOnlyInvalidatesItWhenVisibleContentChanges() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    let item = LibraryCollectionItem()
    let row = LibraryRows.row("one")
    var environment = EnvironmentValues()
    environment.panelImages = panel.controller.images
    item.configure(row: row, others: [], controller: panel.controller, environment: environment)
    let flag = ChangeFlag()
    withObservationTracking {
      _ = item.tile.row
      _ = item.tile.otherDisplays
      _ = item.tile.appearance
    } onChange: { flag.changed = true }
    item.configure(row: row, others: [], controller: panel.controller, environment: environment)
    XCTAssertFalse(flag.changed, "an unchanged collection update must not redraw every tile")
    environment.locale = Locale(identifier: "ko")
    item.configure(row: row, others: [], controller: panel.controller, environment: environment)
    XCTAssertTrue(flag.changed, "the panel's language still reaches a reused tile")
  }

  private func prepare(_ panel: PanelFixture, count: Int = 240) async throws {
    panel.show()
    panel.configureDisplays()
    try panel.installLibrary((0..<count).map {
      LibrarySpec("item\($0)", "Wallpaper \($0)", kind: .projectScene)
    })
    try await panel.loadLibrary()
    try await panel.settleLibrary()
  }

  private func grid(in view: NSView) -> LibraryCollectionCoordinator? {
    if let view = view as? LibraryCollectionScrollView { return view.owner }
    return view.subviews.lazy.compactMap { self.grid(in: $0) }.first
  }

  private func key(
    _ code: UInt16, command: Bool = false, shift: Bool = false, window: NSWindow
  ) -> NSEvent {
    var flags: NSEvent.ModifierFlags = []
    if command { flags.insert(.command) }
    if shift { flags.insert(.shift) }
    return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: code)!
  }

  /// Command-Delete asks to move the focused wallpaper to the Trash, as the Finder's shortcut
  /// does, and Command-Return applies it. Return alone still only chooses it for the inspector,
  /// and a Command key the grid has no use for is left to the menus.
  func testCommandDeleteTrashesAndCommandReturnAppliesTheFocusedTile() async throws {
    // A bridge that really applies: the primary display shows `a`, and `c` is on neither display.
    try await withApplyingPanel { panel, bridge, _ in
      panel.show()
      let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
      defer { hosted.close() }
      try await hosted.settle(0.3)
      let coordinator = try XCTUnwrap(self.grid(in: hosted.hosting.view))
      let controller = panel.controller
      let id = try XCTUnwrap(coordinator.rows.first { $0.id == "c" }?.id)
      coordinator.focus(id, byKeyboard: true)

      XCTAssertFalse(
        coordinator.keyDown(self.key(35, command: true, window: hosted.window)), "Command-P is not the grid's")
      XCTAssertTrue(coordinator.keyDown(self.key(36, window: hosted.window)))
      try await panel.waitUntil { controller.selectedWallpaperID == id }
      XCTAssertEqual(bridge.assignments["primary"], "a", "Return alone chooses the wallpaper for the inspector")

      XCTAssertTrue(coordinator.keyDown(self.key(36, command: true, window: hosted.window)))
      try await panel.waitUntil { bridge.assignments["primary"] == id }

      try await panel.waitUntil { controller.library.canTrash }
      XCTAssertTrue(coordinator.keyDown(self.key(51, command: true, window: hosted.window)))
      try await panel.waitUntil { !panel.dialogs.confirmations.isEmpty }
      XCTAssertEqual(panel.dialogs.confirmations.count, 1, "the Trash still asks first")
      try await panel.waitUntil { !controller.isBusy(PanelActionCoordinator.key("deleteMany")) }
      XCTAssertFalse(hosted.window.isVisible)
    }
  }

  func testBothDeleteShortcutsDiscloseChecksOutsideTheResultsAndCancelKeepsThem() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 8)
    let model = panel.controller.library
    model.selectAllVisible()
    model.setText("Wallpaper 3")
    XCTAssertEqual(model.visibleIDs, ["item3"])
    let hosted = HostedPanel(panel, size: NSSize(width: 760, height: 560))
    defer { hosted.close() }
    try await hosted.settle(0.4)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    coordinator.focus("item3", byKeyboard: true)
    for command in [false, true] {
      let previous = panel.dialogs.confirmations.count
      XCTAssertTrue(coordinator.keyDown(key(51, command: command, window: hosted.window)))
      try await panel.waitUntil { panel.dialogs.confirmations.count > previous && model.canTrash }
      XCTAssertTrue(try XCTUnwrap(panel.dialogs.confirmations.last).detail.contains(L("\(8) selected, \(7) hidden")))
      XCTAssertEqual(model.selectedIDs.count, 8)
    }
  }

  func testLayoutQueriesOnlyIntersectingRowsAndKeepsSweepCoordinatesInSync() {
    let layout = LibraryCollectionLayout()
    layout.configure(viewport: CGSize(width: 1000, height: 700), preferredWidth: 140, count: 10_000)
    for y: CGFloat in [0, 3_200, 100_000] {
      let visible = layout.layoutAttributesForElements(in: CGRect(x: 0, y: y, width: 1000, height: 700))
      XCTAssertFalse(visible.isEmpty)
      XCTAssertLessThan(visible.count, 40, "query cost depends on the viewport, not the library size")
      var geometry = layout.geometry
      geometry.offsetY = y
      for attributes in visible {
        let center = CGPoint(x: attributes.frame.midX, y: attributes.frame.midY - y)
        XCTAssertEqual(geometry.index(at: center, count: 10_000), attributes.indexPath?.item)
      }
    }
    XCTAssertFalse(layout.shouldInvalidateLayout(forBoundsChange: CGRect(x: 0, y: 5000, width: 1000, height: 700)))
  }

  func testAllModesShareHitTestingAndBoundedLayoutAtEveryZoom() throws {
    let layout = LibraryCollectionLayout()
    for mode in LibraryViewMode.allCases {
      for zoom in TileGridLayout.zoomWidths {
        for width: CGFloat in [404, 760, 1059, 1060, 1061, 1240] {
          let height: CGFloat = mode == .preview ? LibraryCollectionLayout.stripHeight(zoom) : 480
          let viewport = CGSize(width: width, height: height)
          layout.configure(viewport: viewport, preferredWidth: zoom, count: 10_000, mode: mode)
          var geometry = layout.geometry
          let offset = try XCTUnwrap(geometry.offsetToShow(index: 7312, in: CGRect(origin: .zero, size: viewport), center: true))
          let origin = geometry.scrollPoint(offset)
          let visible = layout.layoutAttributesForElements(in: CGRect(origin: origin, size: viewport))
          XCTAssertLessThan(visible.count, 64)
          XCTAssertTrue(visible.contains { $0.indexPath?.item == 7312 })
          geometry.offset = offset
          let frame = geometry.frame(ofIndex: 7312)
          XCTAssertEqual(geometry.index(at: CGPoint(x: frame.midX, y: frame.midY), count: 10_000), 7312)
          XCTAssertGreaterThan(frame.width, 2 * (LibraryGridGeometry.controlSize + LibraryGridGeometry.controlInset + 2))
          if mode == .preview { XCTAssertEqual(geometry.columns, 10_000) }
          if mode == .displays { XCTAssertEqual(geometry.columns, 1) }
          if mode == .gallery {
            XCTAssertEqual(frame.width / (frame.height - LibraryCollectionLayout.captionHeight),
                           LibraryGridGeometry.galleryAspect, accuracy: 0.001)
          }
        }
      }
    }
  }

  func testShortDisplayListConsumesItsAnchorAndContinuesReportingScroll() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    panel.store.librarySnapshot.wallpapers = (0..<24).map { OrganizationFixtures.wallpaper("row\($0)") }
    let model = panel.controller.library
    let last = try XCTUnwrap(model.visibleIDs.last)
    model.focusChanged(last, isFocused: true, byKeyboard: true)
    model.setViewMode(.displays)
    let coordinator = LibraryCollectionCoordinator(model: model, restoring: 0)
    defer { coordinator.stop() }
    coordinator.scrollView.setFrameSize(CGSize(width: 420, height: 84))
    coordinator.scrollView.tile()
    coordinator.update(rows: model.visibleRows, otherDisplays: [], environment: EnvironmentValues(),
      preferredWidth: 140, scrollToTopCount: model.scrollToTopCount)
    XCTAssertGreaterThan(model.geometry.viewport.height, 0)
    XCTAssertLessThan(model.geometry.viewport.height, 100)
    XCTAssertNil(coordinator.pendingOffset)
    XCTAssertTrue(model.tilesOnScreen.contains(last))
    XCTAssertGreaterThan(model.scrollOffset, 100)
    coordinator.scroll(to: 36)
    XCTAssertEqual(model.scrollOffset, 36, accuracy: 1)
  }

  func testRapidScrollReusesHostsAndReportsOnlyVisiblePreviewIDs() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel)
    let hosted = HostedPanel(panel, size: NSSize(width: 1400, height: 860))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    var hosts = Set<ObjectIdentifier>()
    var largestVisible = 0
    for index in 0..<20 {
      let target = CGFloat(index % 2 == 0 ? 3000 : 0)
      coordinator.scroll(to: target)
      coordinator.collection.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(5))
      let items = coordinator.collection.visibleItems()
      XCTAssertFalse(items.isEmpty)
      largestVisible = max(largestVisible, items.count)
      hosts.formUnion(items.map { ObjectIdentifier($0.view) })
      XCTAssertLessThan(panel.controller.library.tilesOnScreen.count, 50)
      let viewport = coordinator.scrollView.contentView.bounds
      for id in panel.controller.library.tilesOnScreen {
        let row = try XCTUnwrap(coordinator.rows.firstIndex { $0.id == id })
        let frame = coordinator.gridLayout.geometry.frame(ofIndex: row)
        XCTAssertGreaterThanOrEqual(frame.intersection(viewport).height, frame.height * 0.25 - 1)
      }
    }
    XCTAssertLessThanOrEqual(hosts.count, largestVisible * 3,
      "fast reversals must reuse a bounded pool of hosts, not keep building the library")
    XCTAssertFalse(hosted.window.isVisible)
  }

  func testKeyboardMovesFocusByRowsAndCanReachOffscreenLastTile() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 60)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
    coordinator.focus(coordinator.rows[0].id, byKeyboard: true)
    coordinator.collection.keyDown(with: key(125, window: hosted.window))
    XCTAssertEqual(panel.controller.library.focusedID, coordinator.rows[coordinator.gridLayout.geometry.columns].id)
    coordinator.collection.keyDown(with: key(119, window: hosted.window))
    XCTAssertEqual(panel.controller.library.focusedID, coordinator.rows.last?.id)
    XCTAssertGreaterThan(panel.controller.library.scrollOffset, 0)
    coordinator.collection.keyDown(with: key(115, window: hosted.window))
    XCTAssertEqual(panel.controller.library.focusedID, coordinator.rows.first?.id)
    XCTAssertLessThanOrEqual(panel.controller.library.scrollOffset, LibraryGridGeometry.insets.top)
    XCTAssertFalse(hosted.window.isVisible)
  }

  func testReorderingAndReturningFocusRevealTheSameWallpaperInEachLayout() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 64)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let model = panel.controller.library
    let inspected = panel.controller.selectedWallpaperID
    XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
    func position(_ id: String) -> String {
      let index = model.gridIndex()[id] ?? -1
      let frame = coordinator.gridLayout.geometry.frame(ofIndex: index)
      let clip = coordinator.scrollView.contentView.bounds
      let document = coordinator.collection.frame
      return "target \(index) \(frame) clip \(clip) document \(document), visible \(model.tilesOnScreen.sorted())"
    }
    for mode in LibraryViewMode.allCases {
      model.setViewMode(mode)
      try await hosted.settle(0.2)
      XCTAssertTrue(coordinator.keyDown(key(115, window: hosted.window)))
      let first = try XCTUnwrap(coordinator.rows.first?.id)
      XCTAssertEqual(model.focusedID, first)
      model.toggleSortDirection()
      try await hosted.settle(0.2)
      XCTAssertEqual(coordinator.rows.last?.id, first)
      XCTAssertEqual(model.focusedID, first)
      XCTAssertTrue(model.tilesOnScreen.contains(first), "sort moved focus offscreen in \(mode), \(position(first))")
      XCTAssertTrue(coordinator.item(for: first)?.tile.isFocused == true)

      XCTAssertTrue(hosted.window.makeFirstResponder(nil))
      XCTAssertNil(model.focusedID)
      coordinator.scroll(to: 0)
      XCTAssertFalse(model.tilesOnScreen.contains(first))
      XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
      XCTAssertEqual(model.focusedID, first)
      XCTAssertEqual(coordinator.collection.frame.width, coordinator.gridLayout.collectionViewContentSize.width,
                     accuracy: 1, "The document must retain its scroll range when focus returns in \(mode)")
      XCTAssertTrue(model.tilesOnScreen.contains(first), "returning focus missed the tile in \(mode), \(position(first))")
      XCTAssertTrue(coordinator.item(for: first)?.tile.isFocused == true)
    }
    XCTAssertEqual(panel.controller.selectedWallpaperID, inspected)
    XCTAssertTrue(model.selectedIDs.isEmpty)
    XCTAssertFalse(hosted.window.isVisible)
  }

  func testScrollingAwayFromFocusRevealsTheTargetBeforeSingleTileDelete() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 64)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let model = panel.controller.library
    XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
    XCTAssertTrue(coordinator.keyDown(key(119, window: hosted.window)))
    let last = try XCTUnwrap(coordinator.rows.last)
    coordinator.scroll(to: 0)
    XCTAssertFalse(model.tilesOnScreen.contains(last.id))
    XCTAssertTrue(coordinator.keyDown(key(51, command: true, window: hosted.window)))
    XCTAssertEqual(model.focusedID, last.id)
    XCTAssertTrue(model.tilesOnScreen.contains(last.id))
    try await panel.waitUntil { !panel.dialogs.confirmations.isEmpty }
    XCTAssertTrue(try XCTUnwrap(panel.dialogs.confirmations.last).title.contains(last.title))
    XCTAssertFalse(hosted.window.isVisible)
  }

  func testFirstArrowReestablishesFocusWhenFilteringRemovedThePreviousTarget() async throws {
    // Filmstrip navigation reads options for the focused item. Use a real
    // fixture selection path and verify the display never receives Apply.
    try await withApplyingPanel { panel, bridge, _ in
      panel.show()
      let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
      defer { hosted.close() }
      try await hosted.settle(0.3)
      let model = panel.controller.library
      let coordinator = try XCTUnwrap(self.grid(in: hosted.hosting.view))
      XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
      for mode in LibraryViewMode.allCases {
        model.clearSearch()
        model.setViewMode(mode)
        try await hosted.settle(0.2)
        coordinator.focus("b", byKeyboard: true)
        model.setText("Ocean")
        try await hosted.settle(0.2)
        XCTAssertEqual(model.visibleIDs, ["a"])
        XCTAssertNil(model.focusedID)
        XCTAssertFalse(coordinator.keyDown(self.key(36, command: true, window: hosted.window)))
        XCTAssertFalse(coordinator.keyDown(self.key(51, window: hosted.window)))
        XCTAssertTrue(coordinator.keyDown(self.key(mode == .displays ? 125 : 124, window: hosted.window)))
        XCTAssertEqual(model.focusedID, "a")
        XCTAssertTrue(coordinator.item(for: "a")?.tile.isFocused == true)
        XCTAssertTrue(model.selectedIDs.isEmpty)
      }
      XCTAssertTrue(panel.dialogs.confirmations.isEmpty)
      XCTAssertFalse(hosted.window.isVisible)
      XCTAssertTrue(bridge.applications.isEmpty)
    }
  }

  func testFilmstripArrowsInspectWithoutApplyingAndRespectModifiersDraftsAndSelectionMode() async throws {
    try await withApplyingPanel { panel, bridge, _ in
      panel.show()
      let controller = panel.controller
      let model = controller.library
      model.setViewMode(.preview)
      let hosted = HostedPanel(panel, size: NSSize(width: 760, height: 560))
      defer { hosted.close() }
      try await hosted.settle(0.4)
      let coordinator = try XCTUnwrap(self.grid(in: hosted.hosting.view))
      XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
      let first = coordinator.rows[0].id
      let second = coordinator.rows[1].id
      try await controller.select(first)
      let draft = WallpaperEditorState.FieldKey(wallpaperID: first, fieldID: "primary")
      panel.store.editorState.setScalingText("1.25", key: draft, locale: Locale(identifier: "en_US"))
      coordinator.focus(first, byKeyboard: true)
      XCTAssertTrue(coordinator.keyDown(self.key(124, window: hosted.window)))
      try await panel.waitUntil { controller.selectedWallpaperID == second }
      XCTAssertEqual(model.focusedID, second)
      XCTAssertTrue(coordinator.keyDown(self.key(123, window: hosted.window)))
      try await panel.waitUntil { controller.selectedWallpaperID == first }
      XCTAssertEqual(panel.store.editorState.scalingDrafts[draft]?.value, 1.25)
      XCTAssertTrue(coordinator.keyDown(self.key(124, shift: true, window: hosted.window)))
      try await panel.quiet()
      XCTAssertEqual(model.selectedIDs, [first, second])
      XCTAssertEqual(controller.selectedWallpaperID, first)
      model.clearSelection()
      model.toggleSelecting()
      coordinator.focus(first, byKeyboard: true)
      XCTAssertTrue(coordinator.keyDown(self.key(124, window: hosted.window)))
      try await panel.quiet()
      XCTAssertEqual(model.focusedID, second)
      XCTAssertTrue(model.selectedIDs.isEmpty)
      XCTAssertEqual(controller.selectedWallpaperID, first)
      XCTAssertEqual(panel.store.editorState.scalingDrafts[draft]?.value, 1.25)
      XCTAssertTrue(bridge.applications.isEmpty)
    }
  }

  func testADeepKeyboardAnchorSurvivesSwitchingAxesAndRetainsTheOrderedSelection() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 80)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let model = panel.controller.library
    let ids = model.visibleIDs
    let last = try XCTUnwrap(ids.last)
    model.toggleChecked(ids[1])
    model.toggleChecked(ids[0])
    XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
    XCTAssertTrue(coordinator.keyDown(key(119, window: hosted.window)))
    for mode in [LibraryViewMode.preview, .displays, .gallery] {
      model.setViewMode(mode)
      try await hosted.settle(0.3)
      let active = try XCTUnwrap(grid(in: hosted.hosting.view))
      XCTAssertTrue(active === coordinator)
      XCTAssertEqual(active.gridLayout.geometry.mode, mode)
      XCTAssertEqual(active.rows.map(\.id), ids)
      XCTAssertEqual(model.focusedID, last)
      XCTAssertTrue(model.tilesOnScreen.contains(last), "focus must be visible after switching to \(mode)")
      XCTAssertEqual(model.selectedIDs, [ids[1], ids[0]])
      XCTAssertTrue(active.keyDown(key(115, window: hosted.window)))
      XCTAssertEqual(model.focusedID, ids.first)
      XCTAssertTrue(active.keyDown(key(119, window: hosted.window)))
      XCTAssertEqual(model.focusedID, last)
    }
    XCTAssertFalse(hosted.window.isVisible)
  }

  func testPointerEventsKeepSweepSelectionAndTheEndingClickSemantics() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 60)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let model = panel.controller.library
    model.toggleSelecting()
    func mouse(_ type: NSEvent.EventType, index: Int) -> NSEvent {
      let frame = coordinator.gridLayout.geometry.frame(ofIndex: index)
      let point = coordinator.collection.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
      return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    coordinator.pointerEvent(mouse(.leftMouseDown, index: 0))
    XCTAssertTrue(model.isPointerDown)
    coordinator.pointerEvent(mouse(.leftMouseDragged, index: 2))
    coordinator.pointerEvent(mouse(.leftMouseUp, index: 2))
    XCTAssertFalse(model.isPointerDown)
    XCTAssertTrue(model.isChecked(coordinator.rows[0].id))
    XCTAssertTrue(model.isChecked(coordinator.rows[2].id))
    model.tileClicked(coordinator.rows[2].id, clickCount: 1, modifiers: [])
    XCTAssertTrue(model.isChecked(coordinator.rows[2].id), "the ending click cannot undo the sweep")
  }

  func testScrollPhasesSuspendAndRestoreTileHitTestingAndHover() async throws {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 12)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let collection = coordinator.collection
    let item = try XCTUnwrap(coordinator.item(for: coordinator.rows[0].id))
    let center = NSPoint(x: item.view.bounds.midX, y: item.view.bounds.midY)
    let hitPoint = item.view.convert(center, to: collection.superview)
    let windowPoint = item.view.convert(center, to: nil)

    func assertInteractive(_ expected: Bool, line: UInt = #line) {
      let hit = collection.hitTest(hitPoint)
      if expected {
        XCTAssertTrue(hit?.isDescendant(of: item.view) == true, line: line)
      } else {
        XCTAssertTrue(hit === collection, line: line)
      }
      coordinator.pointerMoved(windowPoint)
      XCTAssertEqual(item.tile.isHovering, expected, line: line)
    }

    final class ScrollEvent: NSEvent, @unchecked Sendable {
      var gesture: Phase = []
      var momentum: Phase = []
      override var phase: Phase { gesture }
      override var momentumPhase: Phase { momentum }
    }
    func scroll(_ gesture: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
      let event = ScrollEvent()
      event.gesture = gesture
      event.momentum = momentum
      coordinator.scrollWheel(event)
    }

    scroll() // A discrete wheel tick has no phases.
    assertInteractive(true)
    scroll(.began)
    assertInteractive(false)
    scroll(.changed)
    scroll(.ended)
    assertInteractive(true)

    scroll(momentum: .began)
    assertInteractive(false)
    scroll(momentum: .changed)
    scroll(momentum: .ended)
    assertInteractive(true)
    scroll(momentum: .began)
    scroll(momentum: .cancelled)
    assertInteractive(true)
    scroll(momentum: .began)
    scroll(.began, momentum: .cancelled)
    assertInteractive(false)
    scroll(.cancelled)
    assertInteractive(true)

    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: coordinator.scrollView)
    assertInteractive(false)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: coordinator.scrollView)
    assertInteractive(true)
  }

  func testShiftArrowExtendsContractsAndReversesContiguousSelectionWhileKeepingReturnAndSelectAll()
    async throws
  {
    let panel = try makeController()
    defer { Task { await panel.shutdown() } }
    try await prepare(panel, count: 24)
    let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
    defer { hosted.close() }
    try await hosted.settle(0.3)
    let coordinator = try XCTUnwrap(grid(in: hosted.hosting.view))
    let model = panel.controller.library
    let cols = coordinator.gridLayout.geometry.columns
    XCTAssertGreaterThanOrEqual(cols, 3)

    XCTAssertTrue(hosted.window.makeFirstResponder(coordinator.collection))
    coordinator.focus(coordinator.rows[1].id, byKeyboard: true)

    // Shift+Right extends across rows[1...2] and anchors on rows[1].
    XCTAssertTrue(coordinator.keyDown(key(124, shift: true, window: hosted.window)))
    XCTAssertEqual(model.focusedID, coordinator.rows[2].id)
    XCTAssertEqual(model.selection.anchor, coordinator.rows[1].id)
    XCTAssertEqual(Set(model.selectedIDs), Set(coordinator.rows[1...2].map(\.id)))

    // Shift+Down extends to the tile one row below rows[2].
    XCTAssertTrue(coordinator.keyDown(key(125, shift: true, window: hosted.window)))
    let downTarget = 2 + cols
    XCTAssertEqual(model.focusedID, coordinator.rows[downTarget].id)
    XCTAssertEqual(model.selection.anchor, coordinator.rows[1].id)
    XCTAssertEqual(Set(model.selectedIDs), Set(coordinator.rows[1...downTarget].map(\.id)))

    // Shift+Up contracts cleanly back to rows[1...2].
    XCTAssertTrue(coordinator.keyDown(key(126, shift: true, window: hosted.window)))
    XCTAssertEqual(model.focusedID, coordinator.rows[2].id)
    XCTAssertEqual(Set(model.selectedIDs), Set(coordinator.rows[1...2].map(\.id)))

    // Two Shift+Left presses shrink to anchor and cross to rows[0...1].
    XCTAssertTrue(coordinator.keyDown(key(123, shift: true, window: hosted.window)))
    XCTAssertEqual(model.selectedIDs, [coordinator.rows[1].id])
    XCTAssertTrue(coordinator.keyDown(key(123, shift: true, window: hosted.window)))
    XCTAssertEqual(Set(model.selectedIDs), Set(coordinator.rows[0...1].map(\.id)))
    XCTAssertEqual(model.selection.anchor, coordinator.rows[1].id)

    // Plain Right moves focus without changing selection, Escape clears, Return selects for inspector.
    XCTAssertTrue(coordinator.keyDown(key(124, window: hosted.window)))
    XCTAssertEqual(model.focusedID, coordinator.rows[1].id)
    XCTAssertEqual(Set(model.selectedIDs), Set(coordinator.rows[0...1].map(\.id)))
    XCTAssertTrue(coordinator.keyDown(key(53, window: hosted.window)))
    XCTAssertTrue(model.selection.isEmpty)

    // ⌘A still selects all visible tiles.
    let selectAll = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
      windowNumber: hosted.window.windowNumber, context: nil, characters: "a",
      charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
    XCTAssertTrue(coordinator.keyDown(selectAll))
    XCTAssertEqual(model.selectedIDs.count, 24)
    XCTAssertFalse(hosted.window.isVisible)
  }
}
