import XCTest

@testable import WallpaperMachine

/// The inspector's General configuration and Displays cards: each setting is its own typed call that
/// reaches the bridge as it was asked, a value a control never offers is refused without a bridge
/// call, and the card's rows follow what the bridge answered.
@MainActor
final class PanelWallpaperSettingsTests: PanelTestCase {
  private func withSettings(_ body: (PanelFixture, SettingsBridge) async throws -> Void) async throws {
    let bridge = SettingsBridge(noPointer: .init())
    let store = BridgeStore(bridge: bridge)
    store.librarySnapshot.wallpapers = [
      BridgeWallpaperEntry(
        id: "wp", title: "wp", kind: .projectScene, supported: true, active: false, selected: true,
        previewPath: nil)
    ]
    store.appSnapshot.selectedWallpaperId = "wp"
    store.settingsSnapshot.displays = [
      OrganizationFixtures.display("primary", title: "Display (1 - Primary)"),
      OrganizationFixtures.display("slow", title: "Slow (2 - Secondary)"),
    ]
    let options = BridgeSnapshotFixtures.options(
      wallpaperId: "wp", kind: .projectScene,
      displayConfigurations: [
        BridgeDisplayConfigRow(
          displayId: "primary", title: "Display (1 - Primary)", enabled: true, scalingMode: .fill,
          scalingFactor: 1, framing: .centered, targetFps: 30, maxFps: 60, muted: false, volume: 1,
          dirty: false, canRestoreDefaults: false),
        BridgeDisplayConfigRow(
          displayId: "slow", title: "Slow (2 - Secondary)", enabled: true, scalingMode: .fill,
          scalingFactor: 1, framing: .centered, targetFps: 30, maxFps: 0, muted: false, volume: 1,
          dirty: false, canRestoreDefaults: false),
      ])
    bridge.options["wp"] = options
    bridge.current = options
    store.wallpaperOptionsSnapshot = options
    bridge.store = store
    let panel = try PanelFixture(store: store, bridge: bridge, displayTitles: .renderer)
    do { try await body(panel, bridge) } catch {
      await panel.shutdown()
      throw error
    }
    await panel.shutdown()
  }

  func testEachSettingReachesTheBridgeAsItsOwnTypedCallAndTheCardFollowsTheAnswer() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      try await controller.setVolume(0.4, for: "wp")
      try await controller.setMuted(true, for: "wp")
      try await controller.setAudioResponseEnabled(false, for: "wp")
      try await controller.setMediaIntegrationEnabled(false, for: "wp")
      try await controller.setDisplayEnabled(false, on: "primary", for: "wp")
      try await controller.setScalingMode(.match, on: "primary", for: "wp")
      try await controller.setScalingFactor(1.5, on: "primary", for: "wp")
      try await controller.setFrameRate(24, on: "primary", for: "wp")

      XCTAssertEqual(
        bridge.calls,
        [
          "volume wp 0.4", "muted wp true", "audioResponse wp false", "mediaIntegration wp false",
          "enabled wp primary false", "scalingMode wp primary match", "scalingFactor wp primary 1.5",
          "fps wp primary 24",
        ])
      let options = try XCTUnwrap(controller.inspectorOptions(for: "wp"))
      XCTAssertEqual(options.volume, Double(Float(0.4)))
      XCTAssertTrue(options.isMuted)
      XCTAssertFalse(options.audioResponseEnabled)
      XCTAssertFalse(options.mediaIntegrationEnabled)
      let display = try XCTUnwrap(options.displays.first)
      XCTAssertFalse(display.isEnabled)
      XCTAssertEqual(display.scalingMode, .match)
      XCTAssertEqual(display.scalingFactor, 1.5)
      XCTAssertEqual(display.frameRate, 24)
      XCTAssertTrue(options.isDirty, "the scale factor is a draft that waits for Apply changes")
      XCTAssertTrue(options.canApply)
    }
  }

  func testAudioResponseRevocationReachesTheHostBeforeTheAcceptedSnapshot() async throws {
    try await withSettings { panel, bridge in
      var deliveries: [String] = []
      panel.store.onAudioResponseChanged = { id, enabled in
        deliveries.append("\(id) \(enabled)")
      }
      panel.store.onSnapshotApplied = { deliveries.append("snapshot") }
      try await panel.controller.setAudioResponseEnabled(false, for: "wp")
      XCTAssertEqual(deliveries, ["wp false", "snapshot"])
      bridge.audioResponseFailure = InspectorTestRefusal()
      do {
        try await panel.controller.setAudioResponseEnabled(true, for: "wp")
        XCTFail("The requested change should have been refused")
      } catch {}
      XCTAssertEqual(deliveries.filter { $0 != "snapshot" }, ["wp false"])
    }
  }

  func testMediaConsentReachesHostsOnlyAfterAcceptanceAndBeforePublishingTheSnapshot() async throws {
    try await withSettings { panel, bridge in
      var deliveries: [String] = []
      panel.store.onMediaIntegrationChanged = { id, enabled in
        deliveries.append("\(id) \(enabled)")
      }
      panel.store.onSnapshotApplied = { deliveries.append("snapshot") }
      try await panel.controller.setMediaIntegrationEnabled(false, for: "wp")
      XCTAssertEqual(deliveries, ["wp false", "snapshot"])
      bridge.mediaFailure = CocoaError(.fileWriteUnknown)
      do {
        try await panel.controller.setMediaIntegrationEnabled(true, for: "wp")
        XCTFail("the setting was refused")
      } catch {}
      XCTAssertEqual(deliveries, ["wp false", "snapshot"])
    }
  }

  func testFitWithBlurredBackdropIsKeptForTheOneDisplayItWasChosenFor() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      try await controller.setScalingMode(.matchBlurred, on: "slow", for: "wp")

      XCTAssertEqual(bridge.calls, ["scalingMode wp slow matchBlurred"])
      let options = try XCTUnwrap(controller.inspectorOptions(for: "wp"))
      XCTAssertEqual(options.displays.map(\.scalingMode), [.fill, .matchBlurred])
      XCTAssertFalse(options.isDirty, "a scaling mode is saved at once, not drafted")
      for display in options.displays {
        XCTAssertTrue(InspectorPolicy.offersBlurredFit(options, display: display))
        XCTAssertTrue(InspectorPolicy.offersBlurredFill(options, display: display))
        XCTAssertEqual(InspectorPolicy.blurredFitNote(for: display), .none)
      }

      try await controller.setScalingMode(.fillBlurred, on: "primary", for: "wp")
      XCTAssertEqual(bridge.calls.last, "scalingMode wp primary fillBlurred")
      let updated = try XCTUnwrap(controller.inspectorOptions(for: "wp"))
      XCTAssertEqual(updated.displays.map(\.scalingMode), [.fillBlurred, .matchBlurred])
    }
  }

  func testAValueNoControlOffersIsRefusedWithoutABridgeCall() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      for volume in [-0.1, 1.1, Double.nan, Double.infinity] {
        await assertInspectorInvalidValue("a volume of \(volume)") {
          try await controller.setVolume(volume, for: "wp")
        }
      }
      for factor in [0, -1, Double.nan, Double.infinity, -Double.infinity] {
        await assertInspectorInvalidValue("a scale factor of \(factor)") {
          try await controller.setScalingFactor(factor, on: "primary", for: "wp")
        }
      }
      for fps in [0, -5, 61, 1000] {
        await assertInspectorInvalidValue("a frame rate of \(fps)") {
          try await controller.setFrameRate(fps, on: "primary", for: "wp")
        }
      }
      await assertInspectorInvalidValue("a frame rate above a display that reports no maximum") {
        try await controller.setFrameRate(2, on: "slow", for: "wp")
      }
      await assertInspectorInvalidValue("a frame rate for a display the wallpaper has no row for") {
        try await controller.setFrameRate(30, on: "gone", for: "wp")
      }
      XCTAssertTrue(bridge.calls.isEmpty, "a refusal reaches no bridge call")
      XCTAssertEqual(controller.errors.actionError, nil)

      // The edges are values like any other.
      try await controller.setVolume(0, for: "wp")
      try await controller.setVolume(1, for: "wp")
      try await controller.setFrameRate(60, on: "primary", for: "wp")
      try await controller.setFrameRate(1, on: "slow", for: "wp")
      try await controller.setScalingFactor(.leastNonzeroMagnitude, on: "primary", for: "wp")
      XCTAssertEqual(bridge.calls.count, 5)
    }
  }

  func testAnUnknownWallpaperIsRefusedByEverySetting() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      let expected = "This wallpaper is no longer installed. Refresh your library."
      let attempts: [(String, () async throws -> Void)] = [
        ("volume", { try await controller.setVolume(0.5, for: "nope") }),
        ("muted", { try await controller.setMuted(true, for: "nope") }),
        ("audio", { try await controller.setAudioResponseEnabled(true, for: "nope") }),
        ("media", { try await controller.setMediaIntegrationEnabled(true, for: "nope") }),
        ("enabled", { try await controller.setDisplayEnabled(true, on: "primary", for: "nope") }),
        ("mode", { try await controller.setScalingMode(.fill, on: "primary", for: "nope") }),
        ("factor", { try await controller.setScalingFactor(1, on: "primary", for: "nope") }),
        ("fps", { try await controller.setFrameRate(30, on: "primary", for: "nope") }),
      ]
      for (name, attempt) in attempts {
        do {
          try await attempt()
          XCTFail("\(name) must be refused")
        } catch {
          XCTAssertEqual(error.localizedDescription, expected, name)
        }
      }
      XCTAssertTrue(bridge.calls.isEmpty)
    }
  }

  func testACaptureThatFailsRollsTheSavedAudioResponseBackByReadingEverythingAgain() async throws {
    try await withSettings { panel, bridge in
      bridge.audioResponseFailure = InspectorTestRefusal()
      let reads = bridge.snapshotReads
      do {
        try await panel.controller.setAudioResponseEnabled(true, for: "wp")
        XCTFail("the capture failure must reach the caller")
      } catch is InspectorTestRefusal {}
      XCTAssertGreaterThan(bridge.snapshotReads, reads, "the store re-reads every snapshot so the switch follows the engine")
    }
  }

  func testTheNewestValueOfASliderLandsLastWhenTheSendsAreChained() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      let store = panel.store
      var release: CheckedContinuation<Void, Never>?
      let running = Task { @MainActor in
        await store.commands.run { await withCheckedContinuation { release = $0 } }
      }
      for _ in 0..<200 where release == nil { await Task.yield() }
      let key = InspectorAction.wallpaperSetting("wp", "volume")
      let tasks = [0.2, 0.5, 0.9].map { volume in
        controller.launch(key, policy: .latestWins) { try await controller.setVolume(volume, for: "wp") }
      }
      XCTAssertTrue(controller.isBusy(key))
      release?.resume()
      _ = await running.value
      for task in tasks { await task.value }
      XCTAssertEqual(bridge.calls, ["volume wp 0.2", "volume wp 0.5", "volume wp 0.9"])
      XCTAssertFalse(controller.isBusy(key))
    }
  }

  func testQueuedInspectorEditsRefuseTheScreenThatInheritedThePrimaryRole() async throws {
    try await withSettings { panel, bridge in
      let controller = panel.controller
      let gate = AsyncGate()
      let running = Task { @MainActor in await panel.store.commands.run { await gate.wait() } }
      await gate.waitUntilWaiting()
      let requests = [
        Task { try await controller.setDisplayEnabled(false, on: "primary", for: "wp") },
        Task { try await controller.setScalingMode(.match, on: "primary", for: "wp") },
        Task { try await controller.setScalingFactor(1.25, on: "primary", for: "wp") },
        Task { try await controller.setFrameRate(24, on: "primary", for: "wp") },
        Task { try await controller.resetDisplayPosition("wp", display: "primary") },
      ]
      defer { gate.open() }
      try await panel.waitUntil { panel.store.commands.waiting.count == requests.count }
      panel.store.settingsSnapshot.displays[0].title = "Replacement (3 - Primary)"
      gate.open()
      _ = await running.value
      for request in requests {
        do {
          try await request.value
          XCTFail("the queued edit was redirected to a replacement display")
        } catch WallpaperDisplayLayoutError.changed {}
      }
      XCTAssertTrue(bridge.calls.isEmpty)
    }
  }

  func testApplyKeepsStagedAndTypedDraftsUntilTheOriginalDisplaysReturn() async throws {
    try await withSettings { panel, bridge in
      try OrganizationFixtures.installWebProject("wp", in: panel.library)
      let controller = panel.controller
      let store = panel.store
      let editor = store.editorState
      let key = WallpaperEditorState.FieldKey(wallpaperID: "wp", fieldID: "slow")
      try await controller.setDisplayEnabled(false, on: "primary", for: "wp")
      editor.setScalingText("1.25", key: key, locale: Locale(identifier: "en_US"))
      let gate = AsyncGate()
      let running = Task { @MainActor in await store.commands.run { await gate.wait() } }
      await gate.waitUntilWaiting()
      let apply = Task { try await controller.apply("wp") }
      defer { gate.open() }
      try await panel.waitUntil { !store.commands.waiting.isEmpty }
      store.settingsSnapshot.displays[0].title = "Replacement (3 - Primary)"
      gate.open()
      _ = await running.value
      do {
        try await apply.value
        XCTFail("the replacement screen cannot inherit the Enabled change")
      } catch WallpaperDisplayLayoutError.changed {}
      XCTAssertEqual(bridge.calls, ["enabled wp primary false"])
      XCTAssertEqual(editor.scalingDrafts[key]?.value, 1.25)
      XCTAssertTrue(try XCTUnwrap(controller.inspectorOptions(for: "wp")).canRevert)

      store.settingsSnapshot.displays[0].title = "Display (1 - Primary)"
      store.attachedPlaybackDisplayIDs = [1]
      do {
        try await controller.apply("wp")
        XCTFail("the disconnected second screen cannot receive a scale")
      } catch is WallpaperActionError {}
      XCTAssertEqual(bridge.calls, ["enabled wp primary false"])
      XCTAssertEqual(editor.scalingDrafts[key]?.text, "1.25")
      store.attachedPlaybackDisplayIDs = [1, 2]
      try await controller.apply("wp")
      XCTAssertEqual(bridge.calls, ["enabled wp primary false", "scalingFactor wp slow 1.25", "apply wp"])
      XCTAssertTrue(editor.stagedDisplays.isEmpty)
      XCTAssertNil(editor.scalingDrafts[key])
    }
  }

  func testAChangedAssignmentKeepsTypedScaleButAnotherPhysicalScreenCannotOverwriteIt() async throws {
    try await withSettings { panel, bridge in
      let store = panel.store
      let key = WallpaperEditorState.FieldKey(wallpaperID: "wp", fieldID: "primary")
      let locale = Locale(identifier: "en_US")
      store.editorState.setScalingText("1.25", key: key, locale: locale)
      store.monitorInformationSnapshot.rows = [OrganizationFixtures.monitor("primary", wallpaper: "other")]
      try store.validateWallpaperDisplayDrafts("wp", options: store.wallpaperOptionsSnapshot)
      XCTAssertTrue(try XCTUnwrap(panel.controller.inspectorOptions(for: "wp")).canApply)
      store.settingsSnapshot.displays[0].title = "Replacement (3 - Primary)"
      let replacement = store.wallpaperDisplayTarget("primary")
      store.editorState.setScalingText("1.5", key: key, locale: locale, target: replacement)
      XCTAssertEqual(store.editorState.scalingDrafts[key]?.text, "1.25")
      do {
        try await panel.controller.apply("wp")
        XCTFail("a local field must remember the screen it was typed on")
      } catch WallpaperDisplayLayoutError.changed {}
      XCTAssertTrue(bridge.calls.isEmpty)
    }
  }

  func testAHiddenScaleDraftSurvivesRefreshAndRevertAllowsAnUnrelatedSave() async throws {
    try await withSettings { panel, bridge in
      try OrganizationFixtures.installWebProject("wp", in: panel.library)
      let controller = panel.controller
      try await controller.setScalingFactor(1.25, on: "primary", for: "wp")
      panel.store.wallpaperOptionsSnapshot?.displayConfigurations.removeFirst()
      panel.store.settingsSnapshot.displays.removeFirst()
      do {
        try await controller.apply("wp")
        XCTFail("a missing row is not permission to forget its draft")
      } catch is WallpaperActionError {}
      XCTAssertEqual(bridge.calls, ["scalingFactor wp primary 1.25"])
      XCTAssertEqual(panel.store.editorState.stagedDisplays.count, 1)
      try await controller.revert("wp")
      XCTAssertTrue(panel.store.editorState.stagedDisplays.isEmpty)
      panel.store.settingsSnapshot.displays = []
      try await controller.apply("wp")
      XCTAssertEqual(bridge.calls, ["scalingFactor wp primary 1.25", "revert wp", "apply wp"])
    }
  }
}

/// A bridge that takes each setting the way the engine does and answers with the wallpaper's
/// options afterwards, and records what it was asked as a line of words.
private final class SettingsBridge: LayoutSnapshotBridge {
  @MainActor weak var store: BridgeStore?
  @MainActor var current: BridgeWallpaperOptionsSnapshot?
  @MainActor var calls: [String] = []
  @MainActor var audioResponseFailure: Error?
  @MainActor var mediaFailure: Error?

  override func wallpaperOptionsSnapshot(wallpaperId: String) async throws -> BridgeWallpaperOptionsSnapshot {
    try await read()
  }

  @MainActor private func read() throws -> BridgeWallpaperOptionsSnapshot {
    guard let current else { throw CancellationError() }
    return current
  }

  override func setVolume(wallpaperId: String, volume: Float) async throws -> BridgeWallpaperMutationBundle {
    try await change("volume \(wallpaperId) \(volume)") { $0.volume = volume }
  }
  override func setMuted(wallpaperId: String, muted: Bool) async throws -> BridgeWallpaperMutationBundle {
    try await change("muted \(wallpaperId) \(muted)") { $0.muted = muted }
  }
  override func setAudioResponseEnabled(wallpaperId: String, enabled: Bool) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("audioResponse \(wallpaperId) \(enabled)", failure: audioResponseFailureNow) {
      $0.audioResponseEnabled = enabled
    }
  }
  override func setMediaIntegrationEnabled(wallpaperId: String, enabled: Bool) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("mediaIntegration \(wallpaperId) \(enabled)", failure: mediaFailure) { $0.mediaIntegrationEnabled = enabled }
  }
  override func setDisplayConfigEnabled(wallpaperId: String, displayId: String, enabled: Bool) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("enabled \(wallpaperId) \(displayId) \(enabled)", dirty: true) { options in
      Self.update(&options, displayId) {
        $0.enabled = enabled
        $0.staged = true
      }
    }
  }
  override func setScalingMode(wallpaperId: String, displayId: String, mode: BridgeScalingMode) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("scalingMode \(wallpaperId) \(displayId) \(mode.word)") { options in
      Self.update(&options, displayId) { $0.scalingMode = mode }
    }
  }
  override func editScalingFactor(wallpaperId: String, displayId: String, factor: Double) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("scalingFactor \(wallpaperId) \(displayId) \(factor)", dirty: true) { options in
      Self.update(&options, displayId) {
        $0.scalingFactor = factor
        $0.staged = true
      }
    }
  }
  override func setDisplayPosition(wallpaperId: String, displayId: String, panX: Double?, panY: Double?)
    async throws -> BridgeWallpaperMutationBundle
  {
    try await change("position \(wallpaperId) \(displayId)") { _ in }
  }
  override func applyWallpaperOptions(wallpaperId: String, userInitiated: Bool) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("apply \(wallpaperId)") { options in
      options.dirty = false
      for index in options.displayConfigurations.indices { options.displayConfigurations[index].staged = false }
    }
  }
  override func cancelWallpaperOptions(wallpaperId: String) async throws -> BridgeWallpaperMutationBundle {
    try await change("revert \(wallpaperId)") { options in
      options.dirty = false
      for index in options.displayConfigurations.indices {
        options.displayConfigurations[index].scalingFactor = 1
        options.displayConfigurations[index].staged = false
      }
    }
  }
  override func setTargetFps(wallpaperId: String, displayId: String, fps: UInt32) async throws
    -> BridgeWallpaperMutationBundle
  {
    try await change("fps \(wallpaperId) \(displayId) \(fps)") { options in
      Self.update(&options, displayId) { $0.targetFps = fps }
    }
  }

  @MainActor private var audioResponseFailureNow: Error? { audioResponseFailure }

  @MainActor private func change(
    _ call: String, failure: Error? = nil, dirty: Bool = false,
    _ edit: (inout BridgeWallpaperOptionsSnapshot) -> Void
  ) throws -> BridgeWallpaperMutationBundle {
    calls.append(call)
    if let failure { throw failure }
    guard var options = current, let store else { throw CancellationError() }
    edit(&options)
    if dirty { options.dirty = true }
    current = options
    return BridgeWallpaperMutationBundle(
      app: store.appSnapshot, library: store.librarySnapshot, wallpaperOptions: options,
      monitorInformation: store.monitorInformationSnapshot, settings: store.settingsSnapshot)
  }

  private static func update(
    _ options: inout BridgeWallpaperOptionsSnapshot, _ display: String,
    _ edit: (inout BridgeDisplayConfigRow) -> Void
  ) {
    options.displayConfigurations = options.displayConfigurations.map { row in
      guard row.displayId == display else { return row }
      var row = row
      edit(&row)
      return row
    }
  }
}

extension BridgeScalingMode {
  fileprivate var word: String {
    switch self {
    case .none: "none"
    case .stretch: "stretch"
    case .match: "match"
    case .fill: "fill"
    case .matchBlurred: "matchBlurred"
    case .fillBlurred: "fillBlurred"
    }
  }
}
