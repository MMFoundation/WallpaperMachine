import WebKit
import XCTest

@testable import WallpaperMachine

@MainActor
final class WebWallpaperHostLifecycleTests: XCTestCase {
  private final class PointerMonitor: WebWallpaperPointerMonitoring {
    var isActive = false
    func setActive(_ active: Bool) { isActive = active }
  }

  private final class Surface: WebWallpaperSurface {
    let page: WebWallpaperPage
    var frame: NSRect
    var posterLayer: CALayer? = CALayer()
    var windowNumber: Int { ObjectIdentifier(self).hashValue }
    private(set) var retired = false
    /// Hosts the page the way `WebWallpaperWindow` does when asked to, so a
    /// suspension can detach the view; otherwise the page has no container.
    private var container: NSView?
    init(_ frame: NSRect, _ page: WebWallpaperPage, attached: Bool = false) {
      self.frame = frame
      self.page = page
      page.webView.setFrameSize(frame.size)
      if attached {
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        page.attach(to: container)
        self.container = container
        posterLayer = container.layer
      }
    }
    /// Whether the held picture was on the content layer at the moment the window was ordered
    /// in; nil until it is. A window that reaches the screen without it shows black.
    private(set) var veiledWhenPresented: Bool?
    private(set) var presentCalls = 0
    private(set) var hiddenCalls: [Bool] = []
    var hasVeil: Bool { posterLayer?.sublayers?.contains { $0.name == SwitchHoldVeil.layerName } == true }
    func setScreenFrame(_ frame: NSRect) { self.frame = frame }
    func present() {
      presentCalls += 1
      veiledWhenPresented = hasVeil
    }
    func setHidden(_ hidden: Bool) { hiddenCalls.append(hidden) }
    func retire() { retired = true }
  }

  private final class Model {
    var surfaces: [Surface] = []
    var states: [HostWallpaperState] = []
    var clock: TimeInterval = 0
    var revision: UInt64 = 0
    var refuseAudio = false
    var refreshRate = 60
    var subscriptions: [Bool] = []
    var deliveryChanges = 0
    var surfaceChanges = 0
    /// What the bridge would answer `reconcile()` with.
    var served: [BridgeWebWallpaper] = []
  }

  @MainActor private final class Fixture {
    let root: URL
    let model = Model()
    let host: WebWallpaperHost
    let pump = WebWallpaperAudioPump(read: { nil })
    let defaults: UserDefaults
    let center = NotificationCenter()
    init(attachedSurfaces: Bool = false, pageTiming: WebWallpaperPage.Timing = .init(),
         switchHold: WallpaperSwitchHold? = nil, displays: [UInt32] = [7],
         mediaRelay: WebWallpaperMediaRelay? = nil) throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try "<!doctype html><script>window.contentVersion = 1</script>".write(
        to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
      try "<!doctype html><script>window.contentVersion = 1</script>".write(
        to: root.appendingPathComponent("other.html"), atomically: true, encoding: .utf8)
      let defaults = TemporaryDefaults.makeForCurrentTest().defaults
      self.defaults = defaults
      let model = model
      host = WebWallpaperHost(fetch: { model.served },
        screens: { displays.map { ($0, NSRect(x: 0, y: 0, width: 320, height: 200)) } },
        refreshRate: { _ in model.refreshRate },
        frameCenter: center,
        audioPump: pump, setAudioSubscribed: { _, _, subscribed in
          model.subscriptions.append(subscribed)
          if model.refuseAudio && subscribed { throw CancellationError() }
        }, mediaRelay: mediaRelay, imagePlacement: StillImagePlacementStore(defaults: defaults, library: root),
        pointerMonitor: PointerMonitor(), pageTiming: pageTiming,
        inspectionEnabled: { WebWallpaperInspection.isEnabled(defaults: defaults) },
        audioClock: { model.clock },
        contentRevision: { model.revision }, switchHold: switchHold, makeSurface: { frame, page in
          let surface = Surface(frame, page, attached: attachedSurfaces)
          model.surfaces.append(surface)
          return surface
        })
      host.onStateChanged = { model.states.append($0) }
      host.onDeliveryStateChanged = { model.deliveryChanges += 1 }
      host.onSurfacesChanged = { model.surfaceChanges += 1 }
    }
    var descriptor: BridgeWebWallpaper {
      .init(displayId: 7, startupRevision: 3, displayKey: "primary", audioSourceDisplayId: 7,
        wallpaperId: "wallpaper", title: "Test", projectPath: root.path, entryFile: "index.html",
        fps: 30, renderScale: 1, paused: false, volume: 1, muted: false, audioResponseEnabled: true,
        mediaIntegrationEnabled: false, propertiesJson: "{}")
    }
    /// Another page of the same project: a different entry file is a different page, so the
    /// host builds a new window for it.
    func replacement(entry: String = "other.html") -> BridgeWebWallpaper {
      var replacement = descriptor
      replacement.wallpaperId = "replacement"
      replacement.entryFile = entry
      return replacement
    }
    func close() {
      host.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(10)
    while !condition() {
      guard Date() < deadline else { throw NSError(domain: "WebHostFixture", code: 1) }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func registerAudio(_ page: WebWallpaperPage) async throws {
    _ = try await page.webView.callAsyncJavaScript(
      "window.wallpaperRegisterAudioListener(bins => { window.lastAudio = bins[0]; });",
      arguments: [:], in: nil, contentWorld: .page)
  }

  private final class MusicWidget: DesktopWidgetSurface {
    var isOnScreen = true
    var title = ""
    func show(_ drawing: DesktopWidgetRendering.Drawing, look: DesktopWidgetRendering.Look,
              padding: CGFloat, frame: NSRect) {
      if case .nowPlaying(let card) = drawing { title = card.title.string }
    }
    func raise() {}
    func remove() {}
  }

  func testDisabledWallpaperStaysPrivateWithAnotherPageAndWidgetUsingTheSameRelay() async throws {
    let provider = FakeSystemMediaProvider()
    provider.properties = .init(title: "First")
    provider.playback = .playing
    provider.timeline = .init(position: 1, duration: 5)
    var cover = SystemMediaThumbnail.empty
    cover.pngBase64DataURL = "data:image/png;base64,iVBORw0KGgo="
    provider.thumbnail = cover
    let session = DesktopMediaSession(provider: provider)
    let fixture = try Fixture(displays: [7, 9], mediaRelay: session.relay)
    defer { fixture.close() }
    let widget = MusicWidget()
    let widgets = DesktopWidgetController(
      defaults: fixture.defaults, center: fixture.center, workspaceCenter: NotificationCenter(),
      screens: { [.init(displayID: 7, uuid: "fake", name: "Main",
                         frame: NSRect(x: 0, y: 0, width: 1024, height: 800), isMain: true)] },
      makeSurface: { widget }, mediaSession: session, spaceTopology: { nil }, makeSpaceMover: { nil })
    widgets.start()
    defer { widgets.stop() }
    _ = try DesktopWidgetStore(defaults: fixture.defaults, center: fixture.center).add(.nowPlaying)
    XCTAssertTrue(widgets.isConsumingMediaSession)
    let script = """
      <!doctype html><script>
        window.received = [];
        wallpaperRegisterMediaStatusListener(e => received.push(e.enabled ? "on" : "off"));
        wallpaperRegisterMediaPropertiesListener(e => received.push(e.title));
        wallpaperRegisterMediaThumbnailListener(e => received.push("cover"));
        wallpaperRegisterMediaTimelineListener(e => received.push("time"));
        wallpaperRegisterMediaPlaybackListener(e => received.push("playback"));
      </script>
      """
    for name in ["index.html", "other.html"] {
      try script.write(to: fixture.root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    var first = fixture.descriptor
    var other = fixture.replacement()
    other.displayId = 9
    other.displayKey = "9"
    other.mediaIntegrationEnabled = true
    await fixture.host.apply([first, other])
    let pages = fixture.model.surfaces.map(\.page)
    let disabled = try XCTUnwrap(pages.first { $0.entryURL.lastPathComponent == "index.html" })
    let enabled = try XCTUnwrap(pages.first { $0 !== disabled })
    func events(_ page: WebWallpaperPage, through value: String) async throws -> [String] {
      let end = Date().addingTimeInterval(5)
      while Date() < end {
        if page.isLoaded, let list = try? await page.webView.evaluateJavaScript("window.received") as? [String],
          list.contains(value) { return list }
        try await Task.sleep(for: .milliseconds(10))
      }
      throw CocoaError(.fileReadUnknown)
    }
    _ = try await events(enabled, through: "First")
    let initial = try await events(disabled, through: "off")
    XCTAssertEqual(initial, ["off"])
    XCTAssertEqual(provider.consumers, 2)

    first.mediaIntegrationEnabled = true
    await fixture.host.apply([first, other])
    _ = try await events(disabled, through: "cover")
    XCTAssertEqual(provider.consumers, 3)
    // Disabling while the previous descriptor is still on the way must take
    // effect before a different display's slow property import completes.
    provider.onPropertiesChanged?(.init(title: "Queued"))
    fixture.host.mediaIntegrationChanged(wallpaperID: first.wallpaperId, enabled: false)
    XCTAssertEqual(provider.consumers, 2)
    await fixture.host.applyFetched([first, other])
    XCTAssertEqual(provider.consumers, 2, "a stale enabled descriptor cannot undo the revocation")
    first.mediaIntegrationEnabled = false
    await fixture.host.apply([first, other])
    XCTAssertEqual(provider.consumers, 2)
    disabled.setPresentationSuspended(true)
    provider.properties = .init(title: "Second")
    provider.onPropertiesChanged?(provider.properties)
    provider.onTimelineChanged?(.init(position: 2, duration: 5))
    disabled.setPresentationSuspended(false)
    _ = try await events(enabled, through: "Second")
    XCTAssertEqual(widget.title, "Second")
    let after = try await events(disabled, through: "cover")
    XCTAssertEqual(after.last, "off")
    XCTAssertFalse(after.contains("Queued"))
    XCTAssertFalse(after.contains("Second"))
    disabled.load()
    let reloaded = try await events(disabled, through: "off")
    XCTAssertEqual(reloaded, ["off"])
    fixture.host.mediaIntegrationChanged(wallpaperID: first.wallpaperId, enabled: true)
    first.mediaIntegrationEnabled = true
    await fixture.host.apply([first, other])
    _ = try await events(disabled, through: "Second")
    XCTAssertEqual(provider.consumers, 3)
    fixture.host.shutdown()
    XCTAssertEqual(provider.consumers, 1, "closing the web host leaves the widget's own subscription intact")
  }

  func testEnergyAttributionFollowsTheLivePageAndSkipsPausedOrMismatchedAssignments() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    var descriptor = fixture.descriptor
    descriptor.renderScale = 0.5
    descriptor.fps = 24
    let settings = BridgeSnapshotFixtures.settings(renderScale: 1, effectiveFrameRateCap: 60)
    func profile(_ id: String = "wallpaper") -> WallpaperEnergyContext? {
      let row = BridgeMonitorInfoRow(displayId: "primary", title: "", wallpaperId: id, wallpaperTitle: "",
        mirrorTargetDisplayId: nil, mirrorTargetTitle: nil, scalingMode: "Fill", targetFps: "60", audioResponse: false)
      return WallpaperEnergyContext.active(assignments: [row], suspendedDisplays: [], nativeVideoDisplays: [],
        settings: settings, web: fixture.host, resolveDisplay: { _ in 7 })
    }
    XCTAssertNil(profile())
    await fixture.host.apply([descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    XCTAssertEqual(profile()?.conditions.renderScale, 0.5)
    XCTAssertEqual(profile()?.conditions.frameRateCap, 24)
    XCTAssertNil(profile()?.conditions.scene)
    XCTAssertNil(profile("other"))
    fixture.host.setPresentationSuspended(true)
    XCTAssertNil(profile())
    fixture.host.setPresentationSuspended(false)
    descriptor.renderScale = 0.75
    await fixture.host.apply([descriptor])
    XCTAssertEqual(profile()?.conditions.renderScale, 0.75)
  }

  func testStartupFailureRetryAndLateCallbacksKeepSurfaceIdentity() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertNil(page.webView.window)
    XCTAssertEqual(fixture.model.states.first?.phase, .loading)
    try await wait { fixture.model.states.last?.phase == .ready }
    XCTAssertEqual(fixture.model.states.last?.startupRevision, 3)
    XCTAssertEqual(fixture.model.states.last?.canRetry, false)
    page.webView(page.webView, didFail: nil, withError: NSError(domain: "fixture", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "late load failure"]))
    XCTAssertEqual(fixture.model.states.last?.phase, .failed)
    XCTAssertEqual(fixture.model.states.last?.canRetry, true)
    fixture.host.retry(wallpaperID: "another", displayID: 7)
    XCTAssertEqual(fixture.model.states.last?.phase, .failed)
    fixture.host.retry(wallpaperID: "wallpaper", displayID: 7)
    XCTAssertEqual(fixture.model.states.last?.phase, .loading)
    XCTAssertEqual(fixture.model.states.last?.canRetry, false)
    try await wait { fixture.model.states.last?.phase == .ready }
    let staleFailure = page.onFailure
    try "<!doctype html><script>window.contentVersion = 2</script>".write(
      to: fixture.root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    fixture.model.revision += 1
    var replacement = fixture.descriptor
    replacement.wallpaperId = "replacement"
    replacement.startupRevision = 4
    await fixture.host.apply([replacement])
    let count = fixture.model.states.count
    staleFailure?("retired document")
    XCTAssertEqual(fixture.model.states.count, count)
    XCTAssertEqual(fixture.model.states.last?.wallpaperID, "replacement")
  }

  // MARK: Pages kept suspended for another desktop

  func testAnUnvisitedPageCommitsItsFrameSuspendsAndIsReusedOnArrival() async throws {
    let fixture = try Fixture(attachedSurfaces: true)
    defer { fixture.close() }
    fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]])
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    let current = try XCTUnwrap(fixture.model.surfaces.last)
    try await fixture.host.preload(fixture.replacement())
    let prepared = try XCTUnwrap(fixture.model.surfaces.last)
    try await wait { fixture.host.wallpaperIsReady("replacement", on: 7) }
    XCTAssertTrue(prepared.page.hostSuspended)
    XCTAssertFalse(current.page.hostSuspended)
    XCTAssertEqual(fixture.host.keptWallpapers(on: 7), ["replacement"])
    let count = fixture.model.surfaces.count
    await fixture.host.apply([fixture.replacement()])
    XCTAssertEqual(fixture.model.surfaces.count, count)
    XCTAssertTrue(fixture.model.surfaces.last === prepared)
    XCTAssertFalse(prepared.page.hostSuspended)
    XCTAssertTrue(current.page.hostSuspended)
  }

  func testCancellingASwitchReleasesOnlyTheIncomingPage() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    let previous = try XCTUnwrap(fixture.model.surfaces.last)
    fixture.host.setSwitchTarget("replacement", on: 7)
    try await fixture.host.preload(fixture.replacement())
    try await wait { fixture.host.wallpaperIsReady("replacement", on: 7) }
    let prepared = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertFalse(previous.page.hostSuspended)
    XCTAssertTrue(prepared.page.hostSuspended)
    fixture.host.setSwitchTarget(nil, on: 7)
    XCTAssertTrue(prepared.retired)
    XCTAssertFalse(previous.retired)
  }

  func testUnvisitedPageIsPreparedWithoutReplacingTheLivePageAndMemoryPressureRetiresIt() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]])
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    let current = try XCTUnwrap(fixture.model.surfaces.last)
    try await fixture.host.preload(fixture.replacement())
    let prepared = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertFalse(current === prepared)
    XCTAssertFalse(current.retired)
    XCTAssertFalse(current.page.hostSuspended)
    XCTAssertTrue(fixture.host.containsWallpaper("replacement", on: 7))
    XCTAssertEqual(fixture.model.states.last?.wallpaperID, "wallpaper", "preloading does not publish a live assignment")
    let lateLoad = prepared.page.onLoaded
    fixture.host.setKeptWallpapers([:])
    lateLoad?()
    XCTAssertTrue(prepared.retired)
    XCTAssertFalse(current.retired)
    XCTAssertFalse(fixture.host.containsWallpaper("replacement", on: 7))
  }

  func testAPageTheDisplayKeepsIsSuspendedWhenItsDesktopIsLeftAndRunsOnWhenItComesBack() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]])
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    let first = try XCTUnwrap(fixture.model.surfaces.last)

    await fixture.host.apply([fixture.replacement()])
    try await wait { fixture.model.states.last?.phase == .ready }
    let second = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertFalse(first === second, "the next desktop's page has a window of its own")
    XCTAssertFalse(first.retired, "the page left behind is kept")
    XCTAssertTrue(first.page.hostSuspended, "and suspended")
    XCTAssertEqual(fixture.host.keptWallpapers(on: 7), ["wallpaper"])
    XCTAssertEqual(fixture.host.keptWindowNumbers, [first.windowNumber])

    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 2, "nothing loads again")
    XCTAssertFalse(first.page.hostSuspended, "the kept page runs on")
    XCTAssertTrue(second.page.hostSuspended, "and the one left now is kept in its turn")
    XCTAssertFalse(second.retired)
    XCTAssertEqual(fixture.host.windowWallpapers, [first.windowNumber: "wallpaper", second.windowNumber: "replacement"])
    XCTAssertEqual(fixture.model.states.last?.wallpaperID, "wallpaper")
    XCTAssertEqual(fixture.model.states.last?.phase, .ready)
  }

  func testKeptPagesAreLetGoWhenThePlanDropsThemAndAPageThatHasNotLoadedIsNotKept() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]])
    await fixture.host.apply([fixture.descriptor])
    let loading = try XCTUnwrap(fixture.model.surfaces.last)
    await fixture.host.apply([fixture.replacement()])
    XCTAssertTrue(loading.retired, "a page that has not loaded would leave its desktop blank")
    try await wait { fixture.model.states.last?.phase == .ready }
    let second = try XCTUnwrap(fixture.model.surfaces.last)

    await fixture.host.apply([])
    XCTAssertFalse(second.retired, "a display that moved to a scene keeps the page too")
    fixture.host.setKeptWallpapers([:])
    XCTAssertTrue(second.retired, "memory pressure or the mode turned off lets go of it")
    XCTAssertTrue(fixture.host.keptWindowNumbers.isEmpty)
  }

  func testFailuresBeforePageCreationDoNotOfferRetry() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    var invalidEntry = fixture.descriptor
    invalidEntry.entryFile = "../outside.html"
    var missingProject = fixture.descriptor
    missingProject.projectPath = fixture.root.appendingPathComponent("missing").path
    for descriptor in [invalidEntry, missingProject] {
      await fixture.host.apply([descriptor])
      XCTAssertTrue(fixture.model.surfaces.isEmpty)
      XCTAssertEqual(fixture.model.states.last?.phase, .failed)
      XCTAssertEqual(fixture.model.states.last?.canRetry, false)
      let count = fixture.model.states.count
      fixture.host.retry(wallpaperID: descriptor.wallpaperId, displayID: descriptor.displayId)
      XCTAssertEqual(fixture.model.states.count, count)
    }
  }

  func testProjectScanFailureDoesNotRetryAnOlderLivePage() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    try FileManager.default.removeItem(at: fixture.root)
    fixture.model.revision += 1
    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.states.last?.phase, .failed)
    XCTAssertEqual(fixture.model.states.last?.canRetry, false)
    let count = fixture.model.states.count
    fixture.host.retry(wallpaperID: "wallpaper", displayID: 7)
    XCTAssertEqual(fixture.model.states.count, count)
    XCTAssertEqual(fixture.model.surfaces.count, 1)
  }

  func testSamePathRefreshLoadsNewBytesButAnUnchangedRefreshReusesThePage() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let first = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { first.isLoaded }
    fixture.model.revision += 1
    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 1)
    try "<!doctype html><script>window.contentVersion = 2</script>".write(
      to: fixture.root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    fixture.model.revision += 1
    // Only the final descriptor is observed; there is no intermediate empty assignment.
    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 2)
    let second = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { second.isLoaded }
    XCTAssertNil(second.webView.window)
    let version = try await second.webView.callAsyncJavaScript("return window.contentVersion",
      arguments: [:], in: nil, contentWorld: .page) as? Int
    XCTAssertEqual(version, 2)
    fixture.model.revision += 1
    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 2)
  }

  /// WebKit fixes a page's drawing cadence when its web view is created, so a
  /// frame rate that reaches or leaves the display's refresh rebuilds the page,
  /// and a change on the same side of it keeps the running document.
  func testFrameRateCrossingTheDisplayRefreshRebuildsThePage() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.model.refreshRate = 120
    var descriptor = fixture.descriptor
    descriptor.fps = 60
    await fixture.host.apply([descriptor])
    let first = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { first.isLoaded }
    descriptor.fps = 90
    await fixture.host.apply([descriptor])
    XCTAssertEqual(fixture.model.surfaces.map(\.page.rendersAtDisplayRefresh), [false])
    descriptor.fps = 120
    await fixture.host.apply([descriptor])
    XCTAssertEqual(fixture.model.surfaces.map(\.page.rendersAtDisplayRefresh), [false, true])
    let fast = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { fast.isLoaded }
    descriptor.paused = true
    await fixture.host.apply([descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 2)
    // A lower ceiling, such as the battery frame rate, must not leave the page
    // drawing at the full refresh.
    descriptor.fps = 30
    await fixture.host.apply([descriptor])
    XCTAssertEqual(fixture.model.surfaces.map(\.page.rendersAtDisplayRefresh), [false, true, false])
  }

  /// A page rebuilt at the display's refresh, or back from it, starts from the
  /// whole descriptor: the render scale, the pause, the frame limit and the
  /// pointer rate of the new cadence, not only what changed with the frame rate.
  func testAPageRebuiltAcrossTheDisplayRefreshStartsFromTheWholeDescriptor() async throws {
    let fixture = try Fixture(pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    fixture.model.refreshRate = 120
    var descriptor = fixture.descriptor
    descriptor.fps = 60
    await fixture.host.apply([descriptor])
    let first = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { first.isLoaded }
    let native = try await pageRatio(first)
    XCTAssertEqual(first.pointerMoveInterval, 1.0 / 60, accuracy: 1e-12)
    descriptor.renderScale = 0.5
    await fixture.host.apply([descriptor])
    try await waitForRatio(first, native * 0.5)

    descriptor.fps = 120
    await fixture.host.apply([descriptor])
    let fast = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertTrue(fast.rendersAtDisplayRefresh)
    XCTAssertEqual(fixture.model.surfaces.count, 2)
    try await wait { fast.isLoaded }
    try await waitForRatio(fast, native * 0.5)
    let fastHandle = try await pageNumber(fast, Self.rafHandle)
    XCTAssertFalse(pacedHandle(fastHandle), "120 fps limits nothing")
    XCTAssertEqual(fast.pointerMoveInterval, 1.0 / 120, accuracy: 1e-12, "hover follows the display's refresh")

    // The battery frame rate takes over: a new page again, paced, and hovering at its own rate.
    descriptor.fps = 30
    await fixture.host.apply([descriptor])
    let slow = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertFalse(slow.rendersAtDisplayRefresh)
    XCTAssertEqual(fixture.model.surfaces.count, 3)
    try await wait { slow.isLoaded }
    try await waitForRatio(slow, native * 0.5)
    let slowHandle = try await pageNumber(slow, Self.rafHandle)
    XCTAssertTrue(pacedHandle(slowHandle), "30 fps is held")
    XCTAssertEqual(slow.pointerMoveInterval, 1.0 / 30, accuracy: 1e-12)

    // Pausing while the rate crosses the refresh again: the new page is built paused
    // and the host detaches it, rather than leaving it running because it is new.
    descriptor.fps = 120
    descriptor.paused = true
    await fixture.host.apply([descriptor])
    let paused = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertTrue(paused.rendersAtDisplayRefresh)
    XCTAssertEqual(fixture.model.surfaces.count, 4)
    try await wait { paused.isLoaded && paused.hostSuspended }
    XCTAssertFalse(fixture.host.isPointerMonitorActive, "a suspended page keeps no global pointer monitor")
  }

  /// The display's refresh is read on every apply: a mode change that crosses
  /// nothing retunes the running page and keeps its document.
  func testADisplayChangingRefreshRetunesTheRunningPageWithoutRebuildingIt() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.model.refreshRate = 120
    var descriptor = fixture.descriptor
    descriptor.fps = 60
    await fixture.host.apply([descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }
    XCTAssertEqual(page.pointerMoveInterval, 1.0 / 60, accuracy: 1e-12)
    let generation = page.documentGeneration

    fixture.model.refreshRate = 48
    await fixture.host.apply([descriptor])
    XCTAssertEqual(page.pointerMoveInterval, 1.0 / 48, accuracy: 1e-12, "a 48 Hz display draws no faster")
    fixture.model.refreshRate = 120
    await fixture.host.apply([descriptor])
    XCTAssertEqual(page.pointerMoveInterval, 1.0 / 60, accuracy: 1e-12)
    XCTAssertEqual(fixture.model.surfaces.count, 1)
    XCTAssertEqual(page.documentGeneration, generation)
  }

  func testOnlyAFrameRateThatReachesAFastDisplaysRefreshDrawsAtIt() {
    let cases: [(fps: UInt32, refresh: Int, expected: Bool)] = [
      (60, 120, false), (119, 120, false), (120, 120, true), (144, 144, true), (90, 90, true),
      (60, 60, false), (48, 48, false), (60, 0, false),
    ]
    for (fps, refresh, expected) in cases {
      XCTAssertEqual(
        WebWallpaperHost.rendersAtDisplayRefresh(fps: fps, refreshRate: refresh), expected,
        "\(fps) fps on a \(refresh) Hz display")
    }
  }

  func testAudioNeedsConfirmationAndSuccessfulDeliveryAndExpires() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }
    try await registerAudio(page)
    try await wait { fixture.host.audioSubscribedDisplayIDs == [7] }
    XCTAssertEqual(fixture.host.deliveryStatus.audioStates["wallpaper"], .subscribed)
    fixture.pump.onSpectrum?(.init(generation: 1, stereo: true, bins: Array(repeating: 0.4, count: 128)))
    try await wait { fixture.host.deliveryStatus.audioStates["wallpaper"] == .delivering }
    XCTAssertNil(fixture.host.deliveryStatus.audioStates["other"])
    fixture.model.clock = 3
    fixture.host.expireAudioDeliveries()
    XCTAssertEqual(fixture.host.deliveryStatus.audioStates["wallpaper"], .subscribed)
    fixture.host.setPresentationSuspended(true)
    XCTAssertEqual(fixture.host.deliveryStatus.audioStates["wallpaper"], .idle)
    XCTAssertTrue(fixture.host.audioSubscribedDisplayIDs.isEmpty)
  }

  func testAudioRevocationDiscardsQueuedFramesAndWaitsForAFreshDescriptorToSubscribe() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let descriptor = fixture.descriptor
    await fixture.host.apply([descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }
    try await registerAudio(page)
    try await wait { fixture.host.audioSubscribedDisplayIDs == [7] }
    var delivered: Bool?
    page.deliverAudio(Array(repeating: 0.5, count: 128)) { delivered = $0 }
    fixture.host.audioResponseChanged(wallpaperID: descriptor.wallpaperId, enabled: false)
    XCTAssertTrue(fixture.host.audioSubscribedDisplayIDs.isEmpty)
    XCTAssertFalse(fixture.pump.isPolling)
    await fixture.host.applyFetched([descriptor])
    try await wait { fixture.model.subscriptions == [true, false] && delivered != nil }
    XCTAssertEqual(delivered, false)
    XCTAssertTrue(fixture.host.audioSubscribedDisplayIDs.isEmpty, "an obsolete descriptor cannot resubscribe")

    fixture.host.audioResponseChanged(wallpaperID: descriptor.wallpaperId, enabled: true)
    XCTAssertEqual(fixture.host.deliveryStatus.audioStates["wallpaper"], .idle)
    await fixture.host.apply([descriptor])
    try await wait { fixture.host.audioSubscribedDisplayIDs == [7] }
    XCTAssertEqual(fixture.model.subscriptions, [true, false, true])
  }

  func testFailedSubscriptionNeverDeliversEvenWhenASpectrumExists() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.model.refuseAudio = true
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }
    try await registerAudio(page)
    try await wait { fixture.host.deliveryStatus.audioStates["wallpaper"] == .failed }
    XCTAssertTrue(fixture.host.audioSubscribedDisplayIDs.isEmpty)
    XCTAssertFalse(fixture.pump.isPolling)
    fixture.pump.onSpectrum?(.init(generation: 1, stereo: true, bins: Array(repeating: 0.4, count: 128)))
    XCTAssertEqual(fixture.host.deliveryStatus.audioStates["wallpaper"], .failed)
  }

  // MARK: - pause suspends the page

  /// The bridge's `paused` flag also carries battery Pause, so this is the path
  /// a pause the user never pressed takes.
  func testPauseDescriptorSuspendsThePageAndReleasesThePointerMonitor() async throws {
    let fixture = try Fixture(pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded && fixture.host.isPointerMonitorActive }
    XCTAssertFalse(page.hostSuspended)

    var paused = fixture.descriptor
    paused.paused = true
    await fixture.host.apply([paused])
    XCTAssertTrue(page.hostSuspended, "a paused page is suspended by the host, not left to setPaused")
    XCTAssertFalse(fixture.host.isPointerMonitorActive, "a suspended page keeps no global pointer monitor")

    await fixture.host.apply([fixture.descriptor])
    XCTAssertFalse(page.hostSuspended)
    XCTAssertTrue(fixture.host.isPointerMonitorActive)
  }

  /// The bridge folds presentation into a descriptor's `paused`, and a presentation
  /// change returns no snapshot to carry that. A descriptor read while the desktop
  /// is covered says paused; once the bridge has resumed, reading the descriptors
  /// again is the only thing that lets the page run, so the owner of the
  /// presentation change calls `reconcile()` after it.
  func testAPausedFlagReadWhileCoveredEndsWithTheCoverOnceTheDescriptorsAreReadAgain() async throws {
    let fixture = try Fixture(pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded && fixture.host.isPointerMonitorActive }

    fixture.host.setPresentationSuspended(true)
    var covered = fixture.descriptor
    covered.paused = true
    await fixture.host.apply([covered])
    XCTAssertTrue(page.hostSuspended)
    XCTAssertFalse(fixture.host.isPointerMonitorActive)

    fixture.host.setPresentationSuspended(false)
    fixture.model.served = [fixture.descriptor]  // the bridge has committed the resume
    fixture.host.reconcile()
    try await wait { !page.hostSuspended }
    XCTAssertFalse(page.hostSuspended, "nothing but the presentation paused it, so it runs again")
    try await wait { fixture.host.isPointerMonitorActive }
    XCTAssertTrue(fixture.host.isPointerMonitorActive)
  }

  /// An edit reaches a paused wallpaper too. The page draws it inside the window,
  /// is detached again with the new frame, and only then are the Space posters
  /// read again, so they come from the frame that shows the edit.
  func testAnEditToAPausedWallpaperRefreshesTheSpacePostersOnceItIsDrawn() async throws {
    let fixture = try Fixture(attachedSurfaces: true, pageTiming: .init(firstFrameGrace: .milliseconds(100)))
    defer { fixture.close() }
    var paused = fixture.descriptor
    paused.paused = true
    await fixture.host.apply([paused])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.hostSuspended && page.suspensionPoster != nil }
    let earlier = try XCTUnwrap(page.suspensionPoster)
    let before = fixture.model.surfaceChanges

    var edited = paused
    edited.propertiesJson = #"{"theme":{"type":"text","value":"dark"}}"#
    await fixture.host.apply([edited])
    try await wait { fixture.model.surfaceChanges > before }
    XCTAssertTrue(page.hostSuspended, "the page is paused again when the posters are read")
    let refreshed = try XCTUnwrap(page.suspensionPoster)
    XCTAssertTrue(refreshed !== earlier, "and they are answered from the frame taken after the edit")
  }

  func testColorChangesApplyToTheLiveAndHeldPageWithoutReloadingOrResuming() async throws {
    let fixture = try Fixture(attachedSurfaces: true, pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    var wallpaper = fixture.descriptor
    wallpaper.engineOptions = BridgeSnapshotFixtures.engineOptionValues(colorEnabled: true, brightness: 25)
    await fixture.host.apply([wallpaper])
    let page = try XCTUnwrap(fixture.model.surfaces.first?.page)
    let container = try XCTUnwrap(page.webView.superview)
    try await wait { page.isLoaded }
    let generation = page.documentGeneration
    XCTAssertFalse(page.webView.layer?.filters?.isEmpty ?? true)
    wallpaper.engineOptions?.brightness = 75
    await fixture.host.apply([wallpaper])
    XCTAssertEqual(page.colors, wallpaper.webColors)
    wallpaper.paused = true
    await fixture.host.apply([wallpaper])
    try await wait { page.suspensionPoster != nil }
    let poster = try XCTUnwrap(page.suspensionPoster)
    let held = try XCTUnwrap(container.subviews.compactMap { $0 as? NSImageView }.first)
    XCTAssertFalse(held.layer?.filters?.isEmpty ?? true)
    let changes = fixture.model.surfaceChanges
    wallpaper.engineOptions = nil
    await fixture.host.apply([wallpaper])
    XCTAssertNil(held.layer?.filters)
    XCTAssertNil(page.webView.layer?.filters)
    XCTAssertTrue(page.hostSuspended)
    XCTAssertTrue(page.suspensionPoster === poster)
    XCTAssertGreaterThan(fixture.model.surfaceChanges, changes)
    XCTAssertEqual(fixture.model.surfaces.count, 1)
    XCTAssertEqual(page.documentGeneration, generation)
  }

  /// The grace expires without any host call, so only the page's own report can
  /// tell the host that the pointer monitor is no longer needed.
  func testTheFirstFrameGraceExpiringReleasesThePointerMonitor() async throws {
    let fixture = try Fixture(pageTiming: .init(firstFrameGrace: .milliseconds(100)))
    defer { fixture.close() }
    var paused = fixture.descriptor
    paused.paused = true
    await fixture.host.apply([paused])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.hostSuspended }
    XCTAssertTrue(page.isLoaded, "the page loaded before it was suspended")
    XCTAssertFalse(fixture.host.isPointerMonitorActive)
  }

  /// The scale arrives with the descriptor, follows every change of it without a
  /// reload, and is part of a document that is loaded again afterwards.
  func testRenderScaleFollowsTheDescriptorAndIsReplayedAfterAReload() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }
    let native = try await pageRatio(page)
    let generation = page.documentGeneration

    var scaled = fixture.descriptor
    scaled.renderScale = 0.5
    await fixture.host.apply([scaled])
    try await waitForRatio(page, native * 0.5)
    XCTAssertEqual(page.documentGeneration, generation, "a scale change must not reload the page")

    scaled.renderScale = 0.75
    await fixture.host.apply([scaled])
    try await waitForRatio(page, native * 0.75)

    // A reload, as after a crash restart, starts from the descriptor's scale.
    page.load()
    try await wait { page.isLoaded }
    try await waitForRatio(page, native * 0.75)

    await fixture.host.apply([fixture.descriptor])
    try await waitForRatio(page, native)
  }

  func testAWallpaperOpenedWithAScaleIsScaledFromItsFirstRead() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    try "<!doctype html><script>window.firstRatio = window.devicePixelRatio</script>".write(
      to: fixture.root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    var scaled = fixture.descriptor
    scaled.renderScale = 0.5
    await fixture.host.apply([scaled])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    try await wait { page.isLoaded }

    // Back at full scale the ratio is the display's own, which the page's very
    // first read must have been half of.
    await fixture.host.apply([fixture.descriptor])
    let deadline = Date().addingTimeInterval(10)
    var doubled = false
    while !doubled && Date() < deadline {
      let value = try? await page.webView.callAsyncJavaScript(
        "return window.devicePixelRatio === window.firstRatio * 2", arguments: [:], in: nil,
        contentWorld: .page)
      doubled = value as? Bool == true
      if !doubled { try await Task.sleep(for: .milliseconds(25)) }
    }
    XCTAssertTrue(doubled, "the first read saw half the display's ratio")
  }

  /// A handle from the page's `requestAnimationFrame`: paced ones sit above 2^30.
  private static let rafHandle = "(() => { const id = requestAnimationFrame(() => {}); cancelAnimationFrame(id); return id; })()"

  private func pacedHandle(_ handle: Double) -> Bool { handle >= 1_073_741_824 }

  private func pageNumber(_ page: WebWallpaperPage, _ expression: String) async throws -> Double {
    let value = try await page.webView.callAsyncJavaScript(
      "return \(expression)", arguments: [:], in: nil, contentWorld: .page)
    return try XCTUnwrap(value as? Double)
  }

  private func pageRatio(_ page: WebWallpaperPage) async throws -> Double {
    try await pageNumber(page, "window.devicePixelRatio")
  }

  private func waitForRatio(_ page: WebWallpaperPage, _ expected: Double) async throws {
    let deadline = Date().addingTimeInterval(10)
    var seen: Double?
    while Date() < deadline {
      seen = try? await pageRatio(page)
      if let seen, abs(seen - expected) < 1e-9 { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTFail("the page's devicePixelRatio is \(String(describing: seen)), expected \(expected)")
  }

  func testTogglingInspectionReachesRunningPages() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.host.start()
    WebWallpaperInspection.setEnabled(false, defaults: fixture.defaults, center: fixture.center)
    await fixture.host.apply([fixture.descriptor])
    let page = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertFalse(page.isInspectable, "a wallpaper opened while inspection is off cannot be attached to")

    WebWallpaperInspection.setEnabled(true, defaults: fixture.defaults, center: fixture.center)
    try await wait { page.isInspectable }

    WebWallpaperInspection.setEnabled(false, defaults: fixture.defaults, center: fixture.center)
    try await wait { !page.isInspectable }
    XCTAssertEqual(fixture.model.surfaces.count, 1, "the page is not reloaded to follow the setting")
  }

  func testAWallpaperOpenedWhileInspectionIsOnIsInspectableFromTheStart() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    WebWallpaperInspection.setEnabled(true, defaults: fixture.defaults, center: fixture.center)
    await fixture.host.apply([fixture.descriptor])
    let first = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertTrue(first.isInspectable)
    try await wait { first.isLoaded }

    // A replacement page is made under the current choice, not the old one.
    WebWallpaperInspection.setEnabled(false, defaults: fixture.defaults, center: fixture.center)
    try "<!doctype html><script>window.contentVersion = 2</script>".write(
      to: fixture.root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    fixture.model.revision += 1
    await fixture.host.apply([fixture.descriptor])
    XCTAssertEqual(fixture.model.surfaces.count, 2)
    let second = try XCTUnwrap(fixture.model.surfaces.last?.page)
    XCTAssertFalse(second === first)
    XCTAssertFalse(second.isInspectable)
  }

  func testPauseFallbackRequestsThisWallpaperAndDoesNotFilterAnAlreadyComposedPoster() async throws {
    let fixture = try Fixture(attachedSurfaces: true, pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
      bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let bytes = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
    var requests: [String] = []
    fixture.host.suspensionPoster = { display, id in
      requests.append("\(display)/\(id)")
      return bytes
    }
    let scaledFrame = try XCTUnwrap(bitmap.cgImage)
    fixture.host.suspensionFrame = { display, id in
      requests.append("scaled/\(display)/\(id)")
      return scaledFrame
    }
    var wallpaper = fixture.descriptor
    wallpaper.engineOptions = BridgeSnapshotFixtures.engineOptionValues(colorEnabled: true, brightness: 25)
    await fixture.host.apply([wallpaper])
    let page = try XCTUnwrap(fixture.model.surfaces.first?.page)
    let container = try XCTUnwrap(page.webView.superview)
    try await wait { page.isLoaded }
    XCTAssertTrue(requests.isEmpty)
    page.requestSuspensionSnapshot = { _, reply in reply(nil) }
    page.setPaused(true)
    XCTAssertEqual(requests, ["7/wallpaper"])
    XCTAssertNotNil(page.suspensionPoster)
    XCTAssertEqual(page.suspensionPosterColors, .identity)
    let image = try XCTUnwrap(container.subviews.compactMap { $0 as? NSImageView }.first)
    XCTAssertTrue(image.layer?.filters?.isEmpty ?? true)
    page.setPaused(false)
    XCTAssertEqual(page.suspensionPosterColors, wallpaper.webColors)
    fixture.host.suspensionPoster = nil
    page.setPaused(true)
    XCTAssertEqual(requests, ["7/wallpaper", "scaled/7/wallpaper"])
    XCTAssertEqual(page.suspensionPoster?.size, NSSize(width: 2, height: 2))
    XCTAssertEqual(page.suspensionPosterColors, .identity)
  }

  func testASuspendedPageAnswersPosterRequestsFromItsSuspensionPoster() async throws {
    try await checkSuspendedPoster(parked: false)
  }

  func testAPageKeptForAnotherDesktopSuppliesItsReplicaWithoutResuming() async throws {
    try await checkSuspendedPoster(parked: true)
  }

  private func checkSuspendedPoster(parked: Bool) async throws {
    let fixture = try Fixture(attachedSurfaces: true, pageTiming: .init(firstFrameGrace: .zero))
    defer { fixture.close() }
    fixture.host.start()
    if parked { fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]]) }
    await fixture.host.apply([fixture.descriptor])
    let surface = try XCTUnwrap(fixture.model.surfaces.last)
    let page = surface.page
    try await wait { page.isLoaded }

    var paused = fixture.descriptor
    paused.paused = true
    await fixture.host.apply([paused])
    try await wait { page.suspensionPoster != nil }
    XCTAssertFalse(page.isInWindowTree)
    let poster = try XCTUnwrap(page.suspensionPoster)
    let expected = try XCTUnwrap(WebWallpaperHost.rgbaPixels(of: poster))
    if parked { await fixture.host.apply([fixture.replacement()]) }
    // A snapshot of the detached view would now come out at another size, so
    // only the stored frame can produce the expected one.
    page.webView.setFrameSize(NSSize(width: 40, height: 30))

    var frames: [(width: Int, height: Int, context: String)] = []
    let observer = fixture.center.addObserver(
      forName: DesktopPosterNotification.ready, object: nil, queue: .main
    ) { note in
      guard let info = note.userInfo, let width = info["width"] as? Int, let height = info["height"] as? Int
      else { return }
      frames.append((width, height, info["context"] as? String ?? ""))
    }
    defer { fixture.center.removeObserver(observer) }
    fixture.center.post(
      name: DesktopPosterNotification.request, object: surface.posterLayer,
      userInfo: ["context": "space-change"])
    try await wait { !frames.isEmpty }
    XCTAssertEqual(frames.first?.width, expected.width)
    XCTAssertEqual(frames.first?.height, expected.height)
    XCTAssertEqual(frames.first?.context, "space-change")
    XCTAssertTrue(page.hostSuspended)
    XCTAssertFalse(page.isInWindowTree)
  }

  func testAPosterRequestedBeforeThePageHasLoadedIsAnsweredOnceItHas() async throws {
    let fixture = try Fixture(attachedSurfaces: true)
    defer { fixture.close() }
    fixture.host.start()
    var frames: [(loaded: Bool, context: String)] = []
    var page: WebWallpaperPage?
    let observer = fixture.center.addObserver(
      forName: DesktopPosterNotification.ready, object: nil, queue: .main
    ) { note in
      MainActor.assumeIsolated {
        frames.append((page?.isLoaded == true, note.userInfo?["context"] as? String ?? ""))
      }
    }
    defer { fixture.center.removeObserver(observer) }
    await fixture.host.apply([fixture.descriptor])
    let surface = try XCTUnwrap(fixture.model.surfaces.last)
    page = surface.page
    // The poster sync asks as soon as the window opens. The page has nothing of its own
    // on screen yet, so a snapshot now is the empty window.
    XCTAssertFalse(surface.page.isLoaded)
    fixture.center.post(
      name: DesktopPosterNotification.request, object: surface.posterLayer,
      userInfo: ["context": "space-change"])

    try await wait { !frames.isEmpty }
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(frames.first?.loaded, true, "the answer waits for the page, not the empty window")
    XCTAssertEqual(frames.first?.context, "space-change")
  }

  // MARK: Switch hold

  /// A switch hold on a notification center the test owns. The wallpaper on screen answers its
  /// request for a still at once. Its short timers (the first-paint settle) are fired by hand
  /// through `timers`; the 30 s ceiling and the 8 s grace go to `limits`, which no test fires,
  /// so that firing "the next timer" can only mean the settle. Reduce Motion is on, so a
  /// released picture is removed on the spot instead of by a fade timer.
  @MainActor private final class HoldHarness {
    let center = NotificationCenter()
    let timers = ManualSleeper()
    let limits = ManualSleeper()
    /// Time stands still, so a timer's length is exactly the limit it was set for.
    private let instant = ContinuousClock.now
    /// The layer each display's visible wallpaper has, as the hold looks for it.
    var onScreen: [UInt32: CALayer] = [:]
    private(set) var hold: WallpaperSwitchHold!
    private var responder: NSObjectProtocol?

    init() {
      let (timers, limits) = (self.timers, self.limits)
      hold = WallpaperSwitchHold(
        center: center,
        layers: { [unowned self] display in self.onScreen[display].map { [$0] } ?? [] },
        shouldHold: { _ in true },
        reduceMotion: { true },
        sleep: { duration in
          if duration >= .seconds(1) { try await limits.sleep(duration) }
          else { try await timers.sleep(duration) }
        },
        now: { [unowned self] in self.instant })
      responder = center.addObserver(
        forName: DesktopPosterNotification.request, object: nil, queue: nil
      ) { [unowned self] note in
        MainActor.assumeIsolated {
          guard let layer = note.object as? CALayer else { return }
          let red = Data((0..<16).map { [255, 0, 0, 255][$0 % 4] })
          DesktopPosterFrame(pixels: red, width: 2, height: 2, bgra: false).publish(
            for: layer, to: self.center, context: note.userInfo?["context"] as? String)
        }
      }
      hold.start()
    }

    func finish() {
      hold.stop()
      if let responder { center.removeObserver(responder) }
    }

    func state(_ display: UInt32 = 7) -> WallpaperSwitchHold.Phase? { hold.stateForTest(display: display) }
  }

  /// Shows `descriptor` on display 7, then lets the hold take a still of it, as a switch away
  /// from it does.
  private func showAndHold(
    _ descriptor: BridgeWebWallpaper, on fixture: Fixture, _ harness: HoldHarness
  ) async throws -> Surface {
    await fixture.host.apply([descriptor])
    let surface = try XCTUnwrap(fixture.model.surfaces.last)
    harness.onScreen[7] = surface.posterLayer
    await harness.hold.begin(displays: [7])
    // The replacement closes this window, and a closed window is not listed any more.
    harness.onScreen[7] = nil
    return surface
  }

  func testReplacementWindowCarriesTheHeldPictureUntilThePageHasLoaded() async throws {
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    let first = try await showAndHold(fixture.descriptor, on: fixture, harness)
    XCTAssertEqual(harness.state(), .armed)
    XCTAssertEqual(first.veiledWhenPresented, false, "a window opened with nothing held is plain")

    await fixture.host.apply([fixture.replacement()])

    let second = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertFalse(second === first)
    XCTAssertEqual(
      second.veiledWhenPresented, true,
      "the picture is on the window when it reaches the desktop, not added after")
    XCTAssertFalse(first.hasVeil)
    XCTAssertEqual(harness.state(), .onHost)

    // Loading is not enough: the page reports it has finished before it has drawn, so the
    // picture waits for WebKit to commit a frame of it (`WebWallpaperFrameConfirmationTests`
    // shows the wait), not for a fixed delay.
    try await wait { fixture.model.states.last?.phase == .ready }
    try await wait { harness.state() == nil }
    XCTAssertFalse(second.hasVeil, "the picture goes once the page has drawn")
    XCTAssertFalse(
      harness.timers.requested.contains(WebWallpaperHost.firstPaintSettle),
      "a committed frame releases it, not a timer")
  }

  func testAPageThatFailsToLoadReleasesTheHeldPicture() async throws {
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    _ = try await showAndHold(fixture.descriptor, on: fixture, harness)

    // An entry file that is not there: WebKit refuses it, as it does a broken page.
    await fixture.host.apply([fixture.replacement(entry: "missing.html")])
    let second = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertEqual(second.veiledWhenPresented, true)

    try await wait { fixture.model.states.last?.phase == .failed }
    XCTAssertNil(harness.state(), "the failure, and its retry, are not left behind the old picture")
    XCTAssertFalse(second.hasVeil)
    XCTAssertFalse(
      harness.timers.requested.contains(WebWallpaperHost.firstPaintSettle),
      "no wait for a page to paint when it did not load")
  }

  func testAPictureOnAWindowThatClosesWithNoPageToTakeItsPlaceIsReleased() async throws {
    // The display lost its web wallpaper while the replacement was loading: the window the
    // picture sat on is gone, and a later switch must not find it and show it again.
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    _ = try await showAndHold(fixture.descriptor, on: fixture, harness)
    await fixture.host.apply([fixture.replacement()])
    let second = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertEqual(harness.state(), .onHost)

    await fixture.host.apply([])

    XCTAssertNil(harness.state())
    XCTAssertFalse(second.hasVeil)
  }

  func testAnEntryFileOutsideTheProjectReleasesThePictureOnTheWindowItClosed() async throws {
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    _ = try await showAndHold(fixture.descriptor, on: fixture, harness)
    await fixture.host.apply([fixture.replacement()])
    XCTAssertEqual(harness.state(), .onHost)

    await fixture.host.apply([fixture.replacement(entry: "../outside.html")])

    XCTAssertNil(harness.state())
    XCTAssertEqual(fixture.model.states.last?.phase, .failed)
    XCTAssertEqual(fixture.model.surfaces.count, 2, "no window for a page that cannot be loaded")
  }

  func testAClosedWindowLeavesAPictureThatWaitsForAnotherBackendsWindow() async throws {
    // Switching from a web page to a clip: this host closes the page's window on the same
    // snapshot that makes the native host build the clip's, usually first. The picture was
    // kept for the clip's window, so closing the page's must not end it.
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    _ = try await showAndHold(fixture.descriptor, on: fixture, harness)

    await fixture.host.apply([])

    XCTAssertFalse(try XCTUnwrap(fixture.model.surfaces.last).hasVeil)
    XCTAssertEqual(harness.state(), .armed)
    let clipWindow = CALayer()
    XCTAssertTrue(harness.hold.adopt(into: clipWindow, displayID: 7))
    XCTAssertNotNil(clipWindow.sublayers?.first { $0.name == SwitchHoldVeil.layerName })
  }

  func testAClosedWindowLeavesAPictureThatSitsOnASceneLayer() async throws {
    // A page replaced by a scene: the renderer's layer already carries the picture when this
    // host closes the page's window, and the scene has not drawn yet.
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    _ = try await showAndHold(fixture.descriptor, on: fixture, harness)
    let scene = CALayer()
    harness.center.post(
      name: WallpaperSwitchHoldNotification.layerInstalled, object: scene,
      userInfo: [
        WallpaperSwitchHoldNotification.displayIDKey: NSNumber(value: 7),
        WallpaperSwitchHoldNotification.reasonKey: WallpaperSwitchHoldNotification.Reason.replace.rawValue,
      ])
    XCTAssertEqual(harness.state(), .onScene)

    await fixture.host.apply([])

    XCTAssertEqual(harness.state(), .onScene)
    XCTAssertNotNil(scene.sublayers?.first { $0.name == SwitchHoldVeil.layerName })
  }

  func testAReconcileThatKeepsThePageCreatesNoVeil() async throws {
    // A property push, a frame-rate change or an unchanged refresh keeps the page: nothing is
    // switched, so a picture held for another reason is not put over the running page.
    let harness = HoldHarness()
    defer { harness.finish() }
    let fixture = try Fixture(switchHold: harness.hold)
    defer { fixture.close() }
    let first = try await showAndHold(fixture.descriptor, on: fixture, harness)

    var changed = fixture.descriptor
    changed.fps = 15
    changed.propertiesJson = #"{"speed":{"value":3}}"#
    await fixture.host.apply([changed])
    await fixture.host.apply([fixture.descriptor])

    XCTAssertEqual(fixture.model.surfaces.count, 1, "the page was kept")
    XCTAssertFalse(first.hasVeil)
    XCTAssertEqual(harness.state(), .armed, "still waiting for a window that is actually replaced")
  }

  func testWithoutASwitchHoldAReplacementOpensPlain() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    await fixture.host.apply([fixture.descriptor])

    await fixture.host.apply([fixture.replacement()])

    let second = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertEqual(fixture.model.surfaces.count, 2)
    XCTAssertEqual(second.veiledWhenPresented, false)
    XCTAssertNil(second.posterLayer?.sublayers)
  }

  func testPresentationHiddenHidesActiveAndKeptSurfacesAndSuppressesPresentWhileHidden() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    fixture.host.setKeptWallpapers([7: ["wallpaper", "replacement"]])
    await fixture.host.apply([fixture.descriptor])
    try await wait { fixture.model.states.last?.phase == .ready }
    let kept = try XCTUnwrap(fixture.model.surfaces.last)

    await fixture.host.apply([fixture.replacement()])
    try await wait { fixture.model.states.last?.phase == .ready }
    let active = try XCTUnwrap(fixture.model.surfaces.last)

    // Hide withdraws both active and kept windows.
    fixture.host.setPresentationHidden(true)
    XCTAssertEqual(active.hiddenCalls, [true])
    XCTAssertEqual(kept.hiddenCalls, [true])

    // Applying a new surface while hidden must not order it on screen yet.
    var fresh = fixture.descriptor
    fresh.wallpaperId = "third"
    fresh.entryFile = "index.html"
    await fixture.host.apply([fresh])
    let newlyOpened = try XCTUnwrap(fixture.model.surfaces.last)
    XCTAssertEqual(newlyOpened.presentCalls, 0, "new web surfaces stay off-screen while presentation is hidden")

    // Restoring unhides active and kept windows.
    fixture.host.setPresentationHidden(false)
    XCTAssertEqual(newlyOpened.hiddenCalls, [false])
    XCTAssertEqual(active.hiddenCalls, [true, false])
  }
}
