import AppKit
import SwiftUI
import XCTest

@testable import WallpaperMachine

/// The shell drawn in a window that is never shown: sidebar, banners, Now Playing and the toolbar in
/// every language and both appearances at the smallest and the default window, the layout at the
/// sizes of full screen and Split View, and the narrow-window behaviour.
@MainActor
final class ShellRenderTests: PanelTestCase {
  override func tearDown() async throws {
    // Each host bound the shared panel language to its own store.
    restoreSharedPanelLanguage()
    try await super.tearDown()
  }

  private let longError =
    "The wallpaper could not be started: its video track is damaged and cannot be decoded by the system."

  /// A store with a library, two displays, an error and a held wallpaper: everything the shell draws.
  private func busyStore() async throws -> BridgeStore {
    let (store, bridge) = makeStore()
    try await ShellFixtures.seed(store, bridge: bridge)
    store.latestBridgeErrorMessage = longError
    store.latestBridgeErrorRevision &+= 1
    store.appSnapshot.heldWallpaperIds = ["w6"]
    return store
  }

  func testTheShellTakesWhateverSizeTheWindowGivesItInEveryLanguageAndAppearance() async throws {
    let store = try await busyStore()
    for language in AppLanguage.supported.map(\.tag) {
      try await withShellHost(store: store, language: language) { host in
        for size in [NSSize(width: 760, height: 560), NSSize(width: 1240, height: 800)] {
          for dark in [false, true] {
            host.setDark(dark)
            host.layout(at: size)
            try await host.settle(250)
            host.layout(at: size)
            let measured = host.hosting.sizeThatFits(in: size)
            let note = "\(language) \(Int(size.width)) \(dark ? "dark" : "light")"
            XCTAssertEqual(measured.width, size.width, accuracy: 1, "\(note): accept the window width")
            XCTAssertLessThanOrEqual(
              measured.height, size.height + 1, "\(note): never force a taller window")
            XCTAssertLessThanOrEqual(
              host.widestSplitView, size.width + 1, "\(note): fit the window, not overflow it")
            XCTAssertFalse(host.window.isVisible, "layout stays offscreen")
          }
        }
      }
    }
  }

  func testThePageAndInspectorStayInsideTheWindowAtFullScreenSplitViewAndMinimumSizes() async throws {
    try await withShellHost(store: try await busyStore()) { host in
      for size in [
        NSSize(width: 1920, height: 1080), NSSize(width: 960, height: 1080),
        NSSize(width: 760, height: 560),
      ] {
        host.layout(at: size)
        try await host.settle(550)
        host.layout(at: size)
        let content = host.window.contentView!.bounds
        for split in host.splitViews {
          let frame = split.convert(split.bounds, to: host.window.contentView)
          XCTAssertGreaterThanOrEqual(frame.minX, -1, "\(Int(size.width)): the split view starts inside")
          XCTAssertLessThanOrEqual(frame.maxX, content.maxX + 1, "\(Int(size.width)): and ends inside")
        }
        // The same destinations move to the toolbar when the sidebar would
        // consume the space the grid needs.
        let page = try XCTUnwrap(host.pageScrollView)
        let frame = page.convert(page.bounds, to: host.window.contentView)
        let leading: CGFloat = size.width < ShellLayout.compactWidth ? 0 : ShellLayout.Columns.navigation
        XCTAssertEqual(frame.minX, leading, accuracy: 2, "\(Int(size.width))")
        XCTAssertGreaterThanOrEqual(frame.width, 404)
        XCTAssertLessThanOrEqual(frame.maxX, content.maxX + 1)
      }
    }
  }

  func testTheWindowTitleAndSubtitleNameThePlaceAndFollowIt() async throws {
    try await withShellHost(store: try await busyStore()) { host in
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle { host.window.title == "All wallpapers" }
      XCTAssertEqual(host.window.subtitle, "8 wallpapers", "the title bar says how many are shown")

      // Settings searches in the same search bar as the other pages.
      XCTAssertTrue(host.hasPageSearchField)
      host.navigation.selection = .settings
      try await host.settle { host.window.title == "Quick Settings" && host.hasPageSearchField }
      XCTAssertEqual(host.window.subtitle, "", "Settings has no count")

      host.navigation.selection = .workshop
      try await host.settle { host.window.title == "Steam Workshop" }
      host.navigation.selection = .pixiv
      try await host.settle { host.window.title == "pixiv" }
    }
  }

  func testEveryLibraryPageOffersTheTargetMenuAndTheInspectorToggleAndSettingsOffersNeither()
    async throws
  {
    try await withShellHost(store: try await busyStore()) { host in
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(400)
      XCTAssertEqual(
        host.contentToolbarItems.count, 4,
        "the app's name, the tabs, the target display menu and the toggle")
      host.navigation.selection = .settings
      try await host.settle(400)
      XCTAssertEqual(host.contentToolbarItems.count, 2, "the app's name and the tabs")
    }
  }

  // MARK: Narrow windows

  /// A store with eight wallpapers and nothing to report: no banner takes room above the grid.
  private func quietStore() async throws -> BridgeStore {
    let (store, bridge) = makeStore()
    try await ShellFixtures.seed(store, bridge: bridge)
    return store
  }

  /// Where scroll bars take room (a mouse attached, or "Show scroll bars: Always"), eight tiles come
  /// within a scroll bar's width of fitting the grid at some height of every narrow window: with the
  /// bar they are narrower and fit, without it they are wider and do not. The grid flipped between
  /// the two on every layout pass and reported each flip, which asked for another pass, until AppKit
  /// ended the app. A crash here ends the test run, so it is the failure.
  ///
  /// The window opens at a saved narrow frame, as `setFrameUsingName` restores one, and is then
  /// resized across every height in the band.
  func testInstalledLaysOutInANarrowWindowOpenedWhereScrollBarsTakeRoom() async throws {
    for width in [760.0, 860.0] {
      try await withShellHost(store: try await quietStore()) { host in
        host.scrollBarsTakeRoom = true
        let frame = host.window.frameRect(
          forContentRect: NSRect(origin: .zero, size: NSSize(width: width, height: 560)))
        host.window.setFrame(frame, display: false)
        host.layoutWindow()
        try await host.settle(100)
        XCTAssertLessThanOrEqual(host.widestSplitView, width + 1, "opened at \(Int(width))")
        try await sweepHeights(of: host, width: width)
      }
    }
  }

  /// The same from a wide window with the inspector open, which a zoom or a tiling jump takes to
  /// the narrow width at once.
  func testInstalledLaysOutWhenTheWindowJumpsToANarrowWidthWhereScrollBarsTakeRoom() async throws {
    try await withShellHost(store: try await quietStore()) { host in
      host.scrollBarsTakeRoom = true
      for width in [760.0, 860.0] {
        // The compact layout waits for the end of a resize. Starting the
        // second jump on a timer could leave the first narrow layout in place.
        host.layout(at: NSSize(width: 1240, height: 800))
        try await host.settle {
          guard let grid = host.pageScrollView as? LibraryCollectionScrollView,
            let shell = grid.owner?.model.controller.shell else { return false }
          return !shell.isCompact && shell.isInspectorShown &&
            abs(grid.frame.width - (1240 - ShellLayout.Columns.navigation - shell.inspectorWidth - 0.5)) < 1
        }
        host.layout(at: NSSize(width: width, height: 560))
        try await sweepHeights(of: host, width: width)
      }
    }
  }

  /// Resizes the window through the heights at which the grid goes from needing a scroll bar to
  /// fitting: the band, below the height that holds all of its content, that the bar's width opens
  /// in the content's height. The band is found by laying out a window tall enough for everything,
  /// since where it falls depends on what else the page draws, and walked in steps smaller than it.
  private func sweepHeights(of host: ShellHost, width: CGFloat) async throws {
    let tall = 1000.0
    host.layout(at: NSSize(width: width, height: tall))
    // Read the natural height only from the fully settled collection. A
    // wider, outgoing frame would meet a lower-bound width check and give us
    // the wrong number of rows for the entire sweep.
    try await host.settle {
      guard let scroll = host.pageScrollView as? LibraryCollectionScrollView,
        let grid = scroll.owner else { return false }
      let geometry = grid.gridLayout.geometry
      return grid.model.controller.shell.isCompact && geometry.isMeasured && grid.rows.count == 8 &&
        abs(geometry.viewport.width - width) < 1 && abs(scroll.frame.width - width) < 1 &&
        abs(grid.collection.frame.width - width) < 1 && scroll.verticalScroller?.isHidden != false
    }
    let scrollView = try XCTUnwrap(host.pageScrollView as? LibraryCollectionScrollView)
    let grid = try XCTUnwrap(scrollView.owner)
    // A collection may expand its document frame to fill a tall viewport. The layout's natural
    // content height is the threshold we need to cross, not that temporary expanded frame.
    let contentHeight = grid.gridLayout.collectionViewContentSize.height
    let fits = contentHeight + (tall - scrollView.frame.height)
    var barShown: Set<Bool> = []
    let lower = max(560.0, fits - 40)
    for height in stride(from: lower, through: fits + 10, by: 2) {
      host.layout(at: NSSize(width: width, height: height))
      if height == lower || height > fits + 8 {
        // At both ends of the band, require AppKit to have committed the
        // expected scrollbar and the corresponding document geometry.
        let needsScroll = height == lower
        try await host.settle {
          host.layoutWindow()
          let overflows = grid.gridLayout.collectionViewContentSize.height > scrollView.contentView.bounds.height
          return overflows == needsScroll && (scrollView.verticalScroller?.isHidden == false) == needsScroll
        }
      } else {
        try await host.settle(10)
      }
      barShown.insert(scrollView.verticalScroller?.isHidden == false)
      XCTAssertLessThanOrEqual(
        host.widestSplitView, width + 1, "\(Int(width)) x \(Int(height))")
    }
    XCTAssertEqual(
      barShown, [false, true], "\(Int(width)): the sweep crosses where the grid starts to need a bar")
  }

  func testTheDownloadsButtonKeepsItsPlaceInTheToolbarOfTheSmallestWindowWhileAJobRuns()
    async throws
  {
    try await withPanel { panel in
      let controller = panel.controller
      // A download that has started and waits for its password: the job stays in flight. SteamCMD
      // is chosen before the library is read, which keeps SteamCMD's setup busy for a moment.
      panel.workshop.steamCMDSetup.selectExisting(at: panel.executable)
      try await panel.waitUntil(timeout: 15) { panel.workshop.steamCMDSetup.selectedRuntime != nil }
      let wanted = WorkshopItem(
        id: "222", title: "Local video", creator: "Fixture", summary: "", previewURL: nil,
        tags: ["Video"], size: 0, subscriptions: 0)
      panel.workshop.selectedItem = wanted
      panel.workshop.username = "localtest"
      controller.remembersSession = false
      try await controller.requestDownload(item: wanted)
      try await panel.waitUntil(timeout: 15) {
        panel.workshop.downloader.download(for: "222")?.worker.prompt == .password
      }
      controller.downloads.closeDialog()
      XCTAssertTrue(DownloadsToolbarButton.isActive(in: controller))
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)

      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      for size in [NSSize(width: 760, height: 560), NSSize(width: 960, height: 640), NSSize(width: ShellLayout.compactWidth, height: 640)] {
        host.layout(at: size)
        try await host.settle(600)
        let note = "\(Int(size.width))"
        let items = host.contentToolbarItems
        XCTAssertEqual(
          items.count, 5,
          "\(note): the app's name, the tabs, the target display menu, Downloads and the toggle")
        let visible = Set((host.window.toolbar?.visibleItems ?? []).map(ObjectIdentifier.init))
        for item in items {
          XCTAssertTrue(
            visible.contains(ObjectIdentifier(item)),
            "\(note): \(item.itemIdentifier.rawValue) is in the toolbar, not in its overflow menu")
        }
        XCTAssertFalse(host.window.title.isEmpty, note)
      }
    }
  }

  func testTheInspectorClosesInANarrowWindowOpensWhenItGrowsAndABannerNeverWidensTheLayout()
    async throws
  {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      panel.store.latestBridgeErrorMessage = longError
      panel.store.latestBridgeErrorRevision &+= 1
      panel.store.appSnapshot.heldWallpaperIds = ["w6"]
      let host = ShellFixtureHost(panel: panel)
      let shell = panel.controller.shell
      defer { host.close() }

      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(400)
      XCTAssertFalse(shell.isCompact)
      XCTAssertTrue(shell.isInspectorShown)

      host.layout(at: NSSize(width: 760, height: 560))
      try await host.settle(900)
      XCTAssertTrue(shell.isCompact)
      XCTAssertFalse(shell.isInspectorShown, "there is no room for it beside a readable grid")
      XCTAssertLessThanOrEqual(host.widestSplitView, 761)

      // The person opens it anyway: the long banners wrap instead of widening the page.
      shell.isInspectorShown = true
      try await host.settle(600)
      XCTAssertTrue(shell.isInspectorShown)
      XCTAssertLessThanOrEqual(host.widestSplitView, 761, "an open inspector and banners still fit")

      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(900)
      XCTAssertFalse(shell.isCompact)
      XCTAssertTrue(shell.isInspectorShown, "the person's choice holds")
    }
  }

  func testShrinkingTheWindowStepByStepWithBannersAndTheInspectorOpenNeverBreaksTheLayout()
    async throws
  {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      panel.store.latestBridgeErrorMessage = longError
      panel.store.latestBridgeErrorRevision &+= 1
      panel.store.appSnapshot.heldWallpaperIds = ["w6"]
      let host = ShellFixtureHost(panel: panel)
      let shell = panel.controller.shell
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(300)
      shell.isInspectorShown = true

      var width = 1240.0
      while width > 760 {
        host.layout(at: NSSize(width: width, height: 640))
        try await host.settle(50)
        XCTAssertLessThanOrEqual(host.widestSplitView, width + 1, "\(Int(width))")
        width -= 23
      }
      host.layout(at: NSSize(width: 760, height: 640))
      try await host.settle(300)
      XCTAssertLessThanOrEqual(host.widestSplitView, 761)
    }
  }

  func testTheFiltersSidebarAndTheInspectorFitTheWindowAtEveryWidth() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let host = ShellFixtureHost(panel: panel)
      let shell = panel.controller.shell
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(300)
      shell.setFiltersShown(true)
      try await host.settle(600)
      XCTAssertTrue(shell.areFiltersShown)
      XCTAssertTrue(shell.isInspectorShown, "a wide window has room for both")
      XCTAssertLessThanOrEqual(host.widestSplitView, 1241)

      var width = 1240.0
      while width > 760 {
        host.layout(at: NSSize(width: width, height: 640))
        try await host.settle(50)
        XCTAssertLessThanOrEqual(host.widestSplitView, width + 1, "\(Int(width))")
        width -= 37
      }
      host.layout(at: NSSize(width: 760, height: 640))
      try await host.settle(900)
      XCTAssertLessThanOrEqual(host.widestSplitView, 761, "both open in the narrowest window")
    }
  }

  func testTheFullWidthMaterialHostDoesNotDisableNestedScrolling() {
    struct MonitorStrip: View {
      @Environment(\.isScrollEnabled) private var canScroll

      var body: some View {
        ScrollView(.horizontal) {
          HStack {
            ForEach(0..<3) { number in
              Text("Display \(number)").frame(width: 280)
                .accessibilityIdentifier(canScroll ? "scrollable-monitor" : "locked-monitor")
            }
          }
        }
      }
    }
    let host = NSHostingView(rootView: PageScrollHost { _ in MonitorStrip() }.frame(width: 420, height: 82))
    host.frame.size = NSSize(width: 420, height: 82)
    host.layoutSubtreeIfNeeded()
    let ids = AccessibilityElement.everything(in: host).compactMap(\.identifier)
    XCTAssertTrue(ids.contains("scrollable-monitor"))
    XCTAssertFalse(ids.contains("locked-monitor"))
    XCTAssertNil(host.window)
  }

  func testAUserPinnedInspectorAndFiltersYieldSpaceAndRestoreAfterResize() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      let shell = panel.controller.shell
      let wide = NSSize(width: 1240, height: 800)
      let narrow = NSSize(width: 760, height: 560)
      host.layout(at: wide)
      try await host.settle(450)
      shell.toggleInspector()
      shell.toggleInspector()
      shell.inspectorWidth = 420
      shell.setFiltersShown(true)
      try await host.settle(400)
      host.layout(at: narrow)
      try await host.settle(850)
      host.layout(at: narrow)
      XCTAssertTrue(shell.areFiltersShown)
      XCTAssertFalse(shell.isInspectorShown)
      XCTAssertGreaterThanOrEqual(panel.controller.library.geometry.viewport.width, 404)
      shell.toggleInspector()
      try await host.settle(450)
      host.layout(at: narrow)
      XCTAssertFalse(shell.areFiltersShown)
      XCTAssertTrue(shell.isInspectorShown)
      XCTAssertGreaterThanOrEqual(panel.controller.library.geometry.viewport.width, 404)
      host.layout(at: wide)
      try await host.settle(850)
      host.layout(at: wide)
      XCTAssertTrue(shell.areFiltersShown)
      XCTAssertTrue(shell.isInspectorShown)
      XCTAssertEqual(shell.inspectorWidth, 420)
      XCTAssertGreaterThanOrEqual(panel.controller.library.geometry.viewport.width, 404)
      XCTAssertFalse(host.window.isVisible)
    }
  }

  // MARK: Popovers and keyboard

  func testChangingThePageClosesAnOpenPopover() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let host = ShellFixtureHost(panel: panel)
      let shell = panel.controller.shell
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(300)
      shell.popover(.history).wrappedValue = true
      XCTAssertTrue(shell.isPopoverOpen)
      panel.navigation.selection = .settings
      try await host.settle(300)
      XCTAssertFalse(shell.isPopoverOpen, "a popover belongs to the page it was opened on")
    }
  }

  func testCommandFPutsTheKeyboardInTheSearchFieldOfEveryPage() async throws {
    try await withPanel { panel in
      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      let controller = panel.controller
      controller.presentation.attach(to: host.window)
      defer { controller.presentation.attach(to: nil) }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(300)
      for selection in [SidebarSelection.wallpaper, .workshop, .pixiv, .settings] {
        await controller.shell.open(selection).value
        try await host.settle { PanelSearchFocus.field(in: host.window) != nil }
        host.window.makeFirstResponder(nil)
        XCTAssertTrue(controller.shell.focusSearch(), "\(selection)")
        let field = try XCTUnwrap(PanelSearchFocus.field(in: host.window))
        let editor = host.window.firstResponder as? NSTextView
        XCTAssertTrue(
          editor?.isFieldEditor == true && editor?.delegate === field,
          "\(selection): the page's field is being edited")
      }
    }
  }

  func testThePageSearchFieldIsNamedForWhatItSearches() async throws {
    try await withPanel { panel in
      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      let names: [(SidebarSelection, String)] = [
        (.wallpaper, L("Search installed wallpapers")), (.workshop, L("Search Steam Workshop")),
        (.pixiv, L("Search pixiv by tag")), (.wallpaper, L("Search installed wallpapers")),
      ]
      for (selection, name) in names {
        await panel.controller.shell.open(selection).value
        try await host.settle {
          PanelSearchFocus.field(in: host.window)?.accessibilityLabel() == name
        }
      }
    }
  }

  func testTheImportPillLeavesTheToolbarOnceItsReportHasBeenSeen() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(400)
      let idle = host.contentToolbarItems.count

      try await panel.importOneWallpaper()
      try await host.settle(400)
      XCTAssertEqual(host.contentToolbarItems.count, idle + 1, "the pill reports the finished import")

      // Opened from the pill and closed in the same turn, so no popover is drawn offscreen.
      let library = panel.controller.library
      library.openImport(from: .pill)
      library.closeImport()
      try await host.settle(400)
      XCTAssertEqual(host.contentToolbarItems.count, idle, "seen: the pill has gone")
    }
  }

  // MARK: The Now Playing card and the sidebar

  func testTheSidebarShowsTheCardOfTheTargetDisplayWithItsArtwork() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge, library: panel.library, count: 3)
      let host = ShellFixtureHost(panel: panel)
      defer { host.close() }
      host.layout(at: NSSize(width: 1240, height: 800))
      try await host.settle(timeout: 10) { panel.controller.nowPlaying.item?.still != nil }
      let card = panel.controller.nowPlaying
      XCTAssertEqual(card.item?.title, ShellFixtures.titles[0])
      let image = try host.png()
      XCTAssertGreaterThan(image.count, 2_000, "something was drawn")
    }
  }

  func testTheNowPlayingBarKeepsItsHeightWhateverTheTargetDisplayShows() async throws {
    try await withPanel { panel in
      @MainActor func height(width: CGFloat) -> CGFloat {
        let hosting = NSHostingView(
          rootView: NowPlayingBar()
            .environment(panel.controller)
            .panelTheme(theme: panel.controller.theme, locale: PanelLocale.shared)
            .frame(width: width))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
      }
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      XCTAssertNotNil(panel.controller.nowPlaying.item)
      for width: CGFloat in [760, 1240] {
        XCTAssertEqual(height(width: width), NowPlayingBar.height, accuracy: 0.5)
      }
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge, primary: nil, secondary: nil)
      XCTAssertNil(panel.controller.nowPlaying.item)
      XCTAssertEqual(
        height(width: 760), NowPlayingBar.height, accuracy: 0.5,
        "the hint keeps to one line instead of growing the bar")
    }
  }

  func testTheNowPlayingDetailsOpenAboveTheBarAndOnePopoverIsOpenAtATime() async throws {
    try await withPanel { panel in
      let shell = panel.controller.shell
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      shell.popover(.nowPlaying).wrappedValue = true
      XCTAssertTrue(shell.isPopoverOpen, "the support prompt waits behind the details")
      shell.popover(.history).wrappedValue = true
      XCTAssertFalse(shell.popover(.nowPlaying).wrappedValue, "Recently used replaces them")
      let hosting = NSHostingView(
        rootView: NowPlayingDetails()
          .environment(panel.controller)
          .environment(\.panelImages, panel.controller.images)
          .panelTheme(theme: panel.controller.theme, locale: PanelLocale.shared))
      hosting.layoutSubtreeIfNeeded()
      XCTAssertEqual(hosting.fittingSize.width, NowPlayingDetails.width, accuracy: 1)
    }
  }

  func testTheCollectionsNoticeWrapsALongSentence() {
    func height(_ text: String) -> CGFloat {
      let hosting = NSHostingView(rootView: CollectionsNote(Text(verbatim: text)).frame(width: 160))
      hosting.frame = NSRect(x: 0, y: 0, width: 160, height: 10)
      hosting.layoutSubtreeIfNeeded()
      return hosting.fittingSize.height
    }
    let line = height("Deleted “Night”.")
    let long = height("Deleted “A very long collection name that does not fit one line”.")
    XCTAssertGreaterThan(long, line * 1.8, "the whole sentence is shown")
  }

  func testNowPlayingPlaylistButtonShowsDayAndNightAndPopoverRestoresWindowTheme() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      panel.playlists.update("primary") { $0.mode = .dayNight }
      let controller = panel.controller

      let hosting = NSHostingView(
        rootView: NowPlayingBar()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared)
          .frame(width: 760))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 80), styleMask: [.borderless],
        backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = hosting
      defer {
        window.contentView = nil
        window.close()
      }
      hosting.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(250))
      hosting.layoutSubtreeIfNeeded()

      let playlistButton = try XCTUnwrap(
        AccessibilityElement.everything(in: hosting).first { $0.identifier == "now-playing-playlist" })
      XCTAssertEqual(playlistButton.label, L("Playlist: \(L("Day and night"))"))

      // Light + seasonal: the seasonal bar uses dark palettes, while its popovers must restore
      // the window's light palettes via panelWindowLook().
      for season in Season.allCases {
        let light = PanelTheme(season: season, appearance: .light)
        let dark = PanelTheme(season: season, appearance: .dark)
        var seenTheme: PanelTheme?
        let probe = NSHostingView(
          rootView: NowPlayingWindowLookProbe { seenTheme = $0 }
            .panelWindowLook()
            .environment(\.panelTheme, dark)
            .environment(\.panelWindowTheme, light))
        probe.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        probe.layoutSubtreeIfNeeded()
        _ = probe.fittingSize
        XCTAssertEqual(
          seenTheme, light,
          "panelWindowLook restores the window's light palette over the dark \(season.rawValue) bar")
      }
      let light = PanelTheme(season: .halloween, appearance: .light)
      let dark = PanelTheme(season: .halloween, appearance: .dark)

      let details = NSHostingView(
        rootView: NowPlayingPlaylistDetails()
          .panelPresentationLocale()
          .panelWindowLook()
          .environment(controller)
          .environment(\.panelTheme, dark)
          .environment(\.panelWindowTheme, light))
      details.layoutSubtreeIfNeeded()
      XCTAssertEqual(details.fittingSize.width, NowPlayingPlaylistDetails.width, accuracy: 1)
    }
  }

  func testAnEmptyPlaylistPageOffersCreationInTheMessage() async throws {
    try await withPanel { panel in
      panel.show()
      panel.controller.shell.open(.playlists)
      let hosted = HostedPanel(panel, size: NSSize(width: 1240, height: 800))
      defer { hosted.close() }
      try await hosted.settle()
      let view = hosted.hosting.view
      let buttons = AccessibilityElement.everything(in: view).filter {
        $0.role == "AXButton" && $0.identifier == "playlist-new"
      }
      XCTAssertEqual(buttons.count, 1)
      let button = try XCTUnwrap(buttons.first)
      let bounds = hosted.window.convertToScreen(view.convert(view.bounds, to: nil))
      XCTAssertGreaterThan(button.frame.midX, bounds.midX)
      XCTAssertGreaterThan(button.frame.midY, bounds.minY + bounds.height * 0.25)
    }
  }

  func testChoosingWorkshopKeepsTheFollowingTabInPlace() async throws {
    try await withShellHost(store: try await busyStore(), language: "en") { host in
      host.layout(at: NSSize(width: 1440, height: 800))
      try await host.settle()
      @MainActor func tab() throws -> CGRect {
        try XCTUnwrap(AccessibilityElement.everything(in: host.hosting.view).first {
          $0.identifier == "tab-pixiv"
        }).frame
      }
      let before = try tab()
      XCTAssertFalse(before.isEmpty)
      host.navigation.selection = .workshop
      try await host.settle { host.window.title == "Steam Workshop" }
      try await host.settle()
      XCTAssertEqual(try tab().midY, before.midY, accuracy: 0.5)
    }
  }

  func testPlaylistsPageShowsThePlaylistItsDisplaysAndItsWallpapers() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let ids = controller.libraryRows.prefix(3).map(\.id)
      let evening = try await controller.createPlaylist(with: ids)
      try await controller.renamePlaylistPlan(evening, to: "Evening shuffle")
      let day = try await controller.createPlaylist()
      try await controller.editPlaylist(day, by: .mode(.dayNight))
      try await controller.applyPlaylistPlan(evening, display: "primary")

      @MainActor func render() async throws -> Set<String> {
        let size = NSRect(x: 0, y: 0, width: 760, height: 900)
        let hosting = NSHostingView(
          rootView: PlaylistsPage()
            .environment(controller)
            .environment(\.panelImages, controller.images)
            .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
        hosting.frame = size
        let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
          window.contentView = nil
          window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        hosting.layoutSubtreeIfNeeded()
        return Set(AccessibilityElement.everything(in: hosting).map(\.identifier))
      }
      controller.playlistsPage.show(evening)
      let rotating = try await render()
      let expected: Set = [
        "playlist-\(evening)", "playlist-\(day)", "playlist-new", "playlist-title", "playlist-rename", "playlist-type",
        "playlist-remove-\(evening)",
        "playlist-display-primary", "playlist-wallpaper-\(ids[0])", "playlist-add",
      ]
      XCTAssertEqual(expected.subtracting(rotating), [])
      controller.playlistsPage.askToDelete(evening)
      let deleting = try await render()
      XCTAssertTrue(
        deleting.isSuperset(of: [
          "playlist-remove-cancel-\(evening)", "playlist-remove-confirm-\(evening)", "playlist-delete-note",
        ]))
      controller.playlistsPage.beginRename(evening)
      XCTAssertNil(controller.playlistsPage.deletingID)
      let renaming = try await render()
      XCTAssertTrue(renaming.contains("playlist-name"))
      controller.playlistsPage.show(day)
      let dayNight = try await render()
      XCTAssertTrue(dayNight.contains("playlist-display-primary"))
    }
  }

  func testALongPlaylistBuildsOnlyTheRowsOnScreen() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let ids = (0..<200).map { "long-\($0)" }
      panel.store.librarySnapshot.wallpapers = ids.map { OrganizationFixtures.wallpaper($0) }
      controller.playlistsPage.show(try await controller.createPlaylist(with: ids))
      let hosting = NSHostingView(
        rootView: PlaylistsPage()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
      let size = NSRect(x: 0, y: 0, width: 760, height: 900)
      hosting.frame = size
      let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = hosting
      defer {
        window.contentView = nil
        window.close()
      }
      hosting.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(300))
      hosting.layoutSubtreeIfNeeded()
      let shown = Set(AccessibilityElement.everything(in: hosting).map(\.identifier))
      XCTAssertTrue(shown.contains("playlist-wallpaper-long-0"))
      XCTAssertFalse(shown.contains("playlist-wallpaper-long-199"))
    }
  }

  /// Each key with the character a Mac keyboard sends for it, after a click on the row; Return confirms. SwiftUI takes the
  /// click only in a window that is ordered in, so this one is transparent and below the desktop.
  func testEitherDeleteKeyRemovesTheSelectedWallpaperFromThePlaylist() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let playlist = try await controller.createPlaylist(with: controller.libraryRows.prefix(3).map(\.id))
      controller.playlistsPage.show(playlist)
      let hosting = NSHostingView(
        rootView: PlaylistsPage()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
      let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
      let scale = max(1, screen.backingScaleFactor)
      let window = WebStillWindow.make(pixels: CGSize(width: 760 * scale, height: 900 * scale), on: screen)
      window.contentView = hosting
      window.orderFrontRegardless()
      defer {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
      }
      hosting.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(300))
      @MainActor func listed() -> [String]? { panel.playlists.plan(id: playlist)?.playlist.wallpaperIDs }

      let row = try XCTUnwrap(
        AccessibilityElement.everything(in: hosting).first { $0.identifier == "playlist-wallpaper-w1" })
      let middle = window.convertPoint(fromScreen: NSPoint(x: row.frame.midX, y: row.frame.midY))
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        try await Task.sleep(for: .milliseconds(100))
      }
      @MainActor func press(_ key: String, _ code: UInt16) throws {
        window.sendEvent(
          try XCTUnwrap(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
              isARepeat: false, keyCode: code)))
      }
      // The next wallpaper is selected after each.
      for (key, code, before, left) in [
        ("\u{7F}", UInt16(51), ["w0", "w1", "w2"], ["w0", "w2"]), ("\u{F728}", 117, ["w0", "w2"], ["w0"]),
      ] {
        try press(key, code)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(listed(), before, "Delete asks first.")
        try press("\r", 36)
        try await panel.waitUntil { listed() == left }
      }
    }
  }

  func testAPlaylistsWallpaperIsRemovedByItsTrashButtonOnlyOnceConfirmed() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let ids = controller.libraryRows.prefix(3).map(\.id)
      let playlist = try await controller.createPlaylist(with: ids)
      controller.playlistsPage.show(playlist)
      let hosting = NSHostingView(
        rootView: PlaylistsPage()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
      let size = NSRect(x: 0, y: 0, width: 760, height: 900)
      hosting.frame = size
      let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = hosting
      defer {
        window.contentView = nil
        window.close()
      }
      @MainActor func press(_ identifier: String) async throws {
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let button = try XCTUnwrap(
          AccessibilityElement.everything(in: hosting).first { $0.role == "AXButton" && $0.identifier == identifier },
          identifier)
        _ = button.object.perform(#selector(NSAccessibilityButton.accessibilityPerformPress))
      }
      @MainActor func listed() -> [String]? { panel.playlists.plan(id: playlist)?.playlist.wallpaperIDs }
      try await press("playlist-remove-\(ids[1])")
      try await press("playlist-remove-cancel-\(ids[1])")
      try await press("playlist-remove-\(ids[1])")
      XCTAssertEqual(listed(), ids, "asking removes nothing")
      try await press("playlist-remove-confirm-\(ids[1])")
      try await panel.waitUntil { listed() == [ids[0], ids[2]] }
    }
  }

  func testTheChooserAddsTheTickedWallpapersInTheOrderTheyWereTicked() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let choices = Array(controller.automationTargets.wallpapers.prefix(3))
      var added: [[String]] = []
      var dismissals = 0
      let hosting = NSHostingView(
        rootView: WallpaperThumbnailChooser(
          title: "Add to playlist", wallpapers: choices, selected: nil, onAdd: { added.append($0) },
          onDismiss: { dismissals += 1 }
        )
        .environment(controller)
        .environment(\.panelImages, controller.images)
        .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
      let size = NSRect(x: 0, y: 0, width: 560, height: 460)
      hosting.frame = size
      let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = hosting
      defer {
        window.contentView = nil
        window.close()
      }
      @MainActor func press(_ matches: (AccessibilityElement) -> Bool) async throws {
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let button = try XCTUnwrap(
          AccessibilityElement.everything(in: hosting).first { $0.role == "AXButton" && matches($0) })
        _ = button.object.perform(#selector(NSAccessibilityButton.accessibilityPerformPress))
      }
      for index in [2, 0, 1, 0] { try await press { $0.label == choices[index].title } }
      XCTAssertEqual(dismissals, 0, "ticking keeps the chooser open")
      try await press { $0.identifier == "wallpaper-chooser-add" && $0.label == "Add 2 wallpapers" }
      XCTAssertEqual(added, [[choices[2].target.id, choices[1].target.id]])
      XCTAssertEqual(dismissals, 1)
    }
  }

  func testNowPlayingPlaylistDetailsExposesInlineStartOrderIntervalAndStopControls() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      panel.playlists.update("primary") {
        $0.mode = .off
        $0.source = .favorites
        $0.order = .shuffle
      }
      controller.favoriteIDs = ["w0"]
      let offState = controller.playlistState(for: "primary")
      XCTAssertEqual(
        NowPlayingPlaylistDetails.startSource(for: offState, controller: controller), .favorites,
        "Play reuses the saved playable source")

      // If the saved source has no playable wallpapers, Play falls back to All wallpapers.
      controller.favoriteIDs = []
      XCTAssertEqual(
        NowPlayingPlaylistDetails.startSource(for: offState, controller: controller), .all)

      @MainActor func renderIdentifiers() async throws -> (ids: Set<String>, width: CGFloat) {
        let hosting = NSHostingView(
          rootView: NowPlayingPlaylistDetails()
            .panelPresentationLocale()
            .environment(controller)
            .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
        let size = NSRect(x: 0, y: 0, width: NowPlayingPlaylistDetails.width, height: 320)
        hosting.frame = size
        let window = NSWindow(
          contentRect: size,
          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
          window.contentView = nil
          window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        hosting.layoutSubtreeIfNeeded()
        let ids = Set(AccessibilityElement.everything(in: hosting).map(\.identifier))
        return (ids, hosting.fittingSize.width)
      }

      let offRender = try await renderIdentifiers()
      XCTAssertEqual(offRender.width, NowPlayingPlaylistDetails.width, accuracy: 1)
      XCTAssertTrue(offRender.ids.contains("now-playing-playlist-start"))
      XCTAssertTrue(offRender.ids.contains("now-playing-playlist-order"))
      XCTAssertTrue(offRender.ids.contains("now-playing-playlist-interval"))
      XCTAssertFalse(offRender.ids.contains("now-playing-playlist-stop"))

      panel.playlists.update("primary") { $0.mode = .rotate }
      let rotatingRender = try await renderIdentifiers()
      XCTAssertEqual(rotatingRender.width, NowPlayingPlaylistDetails.width, accuracy: 1)
      XCTAssertTrue(rotatingRender.ids.contains("now-playing-playlist-skip"))
      XCTAssertTrue(rotatingRender.ids.contains("now-playing-playlist-stop"))
      XCTAssertTrue(rotatingRender.ids.contains("now-playing-playlist-order"))
      XCTAssertTrue(rotatingRender.ids.contains("now-playing-playlist-interval"))
      XCTAssertFalse(rotatingRender.ids.contains("now-playing-playlist-start"))
      XCTAssertTrue(rotatingRender.ids.contains("now-playing-playlist-pause"))

      panel.playlists.setHold(.userPaused, on: "primary")
      let pausedRender = try await renderIdentifiers()
      XCTAssertTrue(pausedRender.ids.contains("now-playing-playlist-resume"))
      XCTAssertFalse(pausedRender.ids.contains("now-playing-playlist-pause"))
    }
  }
}

private struct NowPlayingWindowLookProbe: View {
  let onTheme: @MainActor (PanelTheme) -> Void
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let _ = onTheme(theme)
    Color.clear.frame(width: 1, height: 1)
  }
}
