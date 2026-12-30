import Foundation

/// A display in the target picker: every display is listed, and only an enabled independent one can
/// be chosen.
struct TargetDisplayChoice: Identifiable, Equatable, Sendable {
  let id: String
  /// The display's title, for the toolbar.
  let title: String
  /// The title as the picker lists it: a mirror or a disabled display says so.
  let label: String
  let isSelectable: Bool
}

/// One change to a display, as its controls make it: the typed form of the page's `displaySetting`
/// keys. A value no control offers is refused by `PanelController.setDisplay`.
enum DisplaySetting: Equatable {
  case enabled(Bool)
  case mode(BridgeDisplayMode)
  /// The display to mirror. Never empty: the "Choose display" row sends nothing.
  case mirrorTarget(String)
  case scalingMode(BridgeScalingMode)
  /// Greater than zero.
  case scalingFactor(Double)
  /// From 1 to the highest rate of the display's wallpaper (of the mirror, for a mirror).
  case fps(Int)
  /// From 0 to 1.
  case volume(Float)
  case muted(Bool)
}

extension DisplayRow {
  /// A menu or a drag can outlive the row that started it. The renderer's
  /// hardware ID survives localized display titles in the trailing suffix.
  var playbackTarget: BridgeStore.DisplayEditTarget {
    .init(
      displayID: id, physicalID: ResolvedDisplayTitles.liveDisplayID(id, title: title),
      enabled: enabled, mode: mode, mirrorSourceID: mirrorTarget,
      mirrorPhysicalID: mirrorTarget.flatMap(mirrorSourcePhysicalID), wallpaperID: wallpaperID)
  }

  fileprivate func mirrorSourcePhysicalID(_ id: String) -> UInt32? {
    mirrorTargets.first { $0.id == id }.flatMap { ResolvedDisplayTitles.liveDisplayID(id, title: $0.title) }
  }
}

/// What Settings › Displays shows for the Phase 1 Multi-display span group (Native Video and
/// packaged Still Image wallpapers only).
struct DisplaySpanStatus: Equatable {
  enum UnsupportedKind: Equatable { case scene, web }

  let isEnabled: Bool
  let displayCount: Int
  let unsupportedActiveKind: UnsupportedKind?
  let needsSharedWallpaper: Bool

  var canSpan: Bool { displayCount >= 2 }
}

extension PanelController {
  // MARK: Derived state

  /// Every display the renderer reports, in its order, with the values Settings › Displays shows.
  /// An independent display's scaling, frame rate, volume and mute are those of its own wallpaper's
  /// configuration, read from the options the inspector has open or, for another display's
  /// wallpaper, from `displayOptions` (which Settings fetches while it is on screen); the display's
  /// saved values stand in until then, and for a mirror.
  var displayRows: [DisplayRow] {
    let displays = store.settingsSnapshot.displays
    let titles = displayTitles.resolved()
    let monitors = store.monitorInformationSnapshot.rows
    let open = store.wallpaperOptionsSnapshot
    return displays.map { display in
      let shown = monitors.first { $0.displayId == display.displayId }?.wallpaperId
      let options = shown.flatMap { id -> BridgeWallpaperOptionsSnapshot? in
        guard !id.isEmpty else { return nil }
        return open?.wallpaperId == id ? open : displayOptions.options(for: id)
      }
      return DisplayRow.make(
        display, among: displays, titles: titles, shown: shown, options: options,
        libraryTitle: { id in store.librarySnapshot.wallpapers.first { $0.id == id }?.title })
    }
  }

  /// The enabled independent displays: the ones an apply, a playlist, automatic rules and a
  /// position can reach. **Apply to all displays** counts them (`InspectorPolicy.offersApplyToAll`).
  var standaloneDisplayRows: [DisplayRow] { displayRows.filter(\.isStandalone) }

  /// The displays the target picker lists. A mirror and a disabled display are listed, marked, and
  /// cannot be chosen; the whole picker is disabled while `isStoreBusy`.
  var targetDisplayChoices: [TargetDisplayChoice] {
    displayRows.map { row in
      TargetDisplayChoice(
        id: row.id, title: row.title,
        label: row.isMirror
          ? L("\(row.title) (mirrored)") : row.enabled ? row.title : L("\(row.title) (disabled)"),
        isSelectable: row.isStandalone)
    }
  }

  /// The displays `display`'s wallpaper can be copied to or swapped with: the other enabled
  /// independent displays. Empty when `display` shows no wallpaper of its own, which is when Copy or
  /// swap is not offered at all.
  func transferPeers(of display: String) -> [DisplayRow] {
    let rows = displayRows
    guard let source = rows.first(where: { $0.id == display }), source.wallpaperID != nil,
      source.mode == .standalone
    else { return [] }
    return rows.filter { $0.isStandalone && $0.id != display }
  }

  /// Phase 1 multi-display span status derived from connected displays and their active wallpapers.
  var displaySpanState: DisplaySpanStatus {
    let enabled = displaySpan.isEnabled
    let rows = displayRows
    let enabledRows = rows.filter(\.enabled)
    let kindsByID = Dictionary(
      store.librarySnapshot.wallpapers.map { ($0.id, $0.kind) },
      uniquingKeysWith: { first, _ in first })
    var supportedCounts: [String: Int] = [:]
    var hasScene = false
    var hasInteractiveWeb = false
    for row in enabledRows {
      guard let id = row.wallpaperID, let kind = kindsByID[id] else { continue }
      switch kind {
      case .video:
        supportedCounts[id, default: 0] += 1
      case .webpage:
        if InspectorPolicy.isPackagedStill(id) {
          supportedCounts[id, default: 0] += 1
        } else {
          hasInteractiveWeb = true
        }
      case .projectScene:
        hasScene = true
      case .unknown:
        break
      }
    }
    let unsupported: DisplaySpanStatus.UnsupportedKind? =
      enabled ? (hasScene ? .scene : (hasInteractiveWeb ? .web : nil)) : nil
    let hasSharedSupported = supportedCounts.values.contains { $0 >= 2 }
    return DisplaySpanStatus(
      isEnabled: enabled,
      displayCount: rows.count,
      unsupportedActiveKind: unsupported,
      needsSharedWallpaper: enabled && unsupported == nil && !hasSharedSupported)
  }

  /// Toggles multi-display span for Native Video and Still Image wallpapers.
  func setDisplaySpanEnabled(_ enabled: Bool) async throws {
    try await run(.immediate) {
      displaySpan.setEnabled(enabled)
    }
  }

  // MARK: Actions

  /// `displaySetting`: one change to a display.
  ///
  /// Mirrors own their settings. Independent displays save one field on the wallpaper
  /// shown when the user made the change. The inspector can keep its unsaved edits.
  func setDisplay(_ id: String, _ setting: DisplaySetting) async throws {
    try validate(setting)
    try await setDisplay(try store.displayEditTarget(id), setting)
  }

  /// Controls pass their rendered row so the action coordinator's wait is
  /// covered as well as the subsequent engine command queue.
  func setDisplay(_ display: DisplayRow, _ setting: DisplaySetting) async throws {
    try validate(setting)
    if case .mirrorTarget(let next) = setting,
      store.physicalDisplayID(next) != display.mirrorSourcePhysicalID(next) {
      throw WallpaperDisplayLayoutError.changed
    }
    try await setDisplay(display.playbackTarget, setting)
  }

  private func setDisplay(_ target: BridgeStore.DisplayEditTarget, _ setting: DisplaySetting) async throws {
    let id = target.displayID
    let source: BridgeStore.DisplayEditTarget?
    if case .mirrorTarget(let next) = setting {
      source = try store.displayEditTarget(next)
    } else { source = nil }
    try await run(.queued) {
      let display = try store.validateDisplayEditTarget(target)
      switch setting {
      case .enabled(let enabled):
        try await store.setDisplayEnabledAsync(displayId: id, enabled: enabled)
      case .mode(let mode):
        try await store.setDisplayModeAsync(displayId: id, mode: mode)
      case .mirrorTarget(let next):
        guard display.mode == .mirror, display.mirrorTargets.contains(next), let source,
          try store.validateDisplayEditTarget(source).isIndependent
        else { throw WallpaperDisplayLayoutError.changed }
        try await store.setMirrorTargetAsync(displayId: id, targetDisplayId: next)
      case .scalingMode, .scalingFactor, .fps, .volume, .muted:
        guard display.enabled else { throw WallpaperDisplayLayoutError.changed }
        if display.mode == .mirror {
          try await setMirror(display, setting)
        } else {
          try await setStandalone(target, setting)
        }
      }
    }
  }

  /// `refreshDisplays`: reads the displays again, once the running activation is idle.
  func refreshDisplays() async throws {
    try await run(.queued) { try await store.refreshDisplaysAsync() }
  }

  /// `eject`: the user takes `wallpaperID` off `display`, which also tells the playlist so it does not
  /// fill the display again. Nothing is reported when the display shows another wallpaper by then.
  func eject(_ wallpaperID: String, from display: String) async throws {
    let physical = store.physicalDisplayID(display)
    try await run(.queued) {
      // The assignment can outlive its project. Revalidate the owner on the
      // display itself so Eject can clear it without touching a newer choice.
      try store.validateActivationTarget(display, expectedPhysicalID: physical)
      guard let shown = store.shownWallpaperID(on: display), shown == wallpaperID else {
        if store.installedWallpaperID(wallpaperID) == nil {
          throw WallpaperActionError(message: L("This wallpaper is no longer installed. Refresh your library."))
        }
        throw WallpaperDisplayLayoutError.changed
      }
      try await store.removeWallpaperFromDisplayAsync(
        displayId: display, wallpaperId: shown)
    }
  }

  /// `sceneRetry`: reloads the wallpaper of a scene that stopped, on the enabled display whose live
  /// CoreGraphics id is `physicalDisplayID` (the id a scene report carries). A mirror's scene reloads
  /// on the display it mirrors. Not queued: the store takes the display's activation turn itself,
  /// and a command that waited for the queue it held would never return.
  func retryScene(onPhysicalDisplay physicalDisplayID: UInt32) async throws {
    try await run(.direct) {
      guard
        let display = store.settingsSnapshot.displays.first(where: {
          $0.enabled && ResolvedDisplayTitles.liveDisplayID($0.displayId, title: $0.title) == physicalDisplayID
        })
      else { throw InvalidControlValue() }
      try await store.retryStoppedSceneAsync(displayId: display.displayId)
    }
  }

  // MARK: Helpers

  /// The refusals that depend on the value alone, before the change waits for the queue.
  private func validate(_ setting: DisplaySetting) throws {
    switch setting {
    case .mirrorTarget(let target) where target.isEmpty: throw InvalidControlValue()
    case .scalingFactor(let factor)
    where !(Double.leastNonzeroMagnitude...Double.greatestFiniteMagnitude).contains(factor):
      throw InvalidControlValue()
    case .volume(let volume) where !(0...1).contains(volume): throw InvalidControlValue()
    case .fps(let fps) where fps < 1: throw InvalidControlValue()
    default: return
    }
  }

  /// A mirror display has no wallpaper of its own, so its playback settings are its own.
  private func setMirror(_ display: BridgeDisplaySettingsRow, _ setting: DisplaySetting) async throws {
    let id = display.displayId
    switch setting {
    case .scalingMode(let mode):
      try await store.setMirrorScalingModeAsync(displayId: id, mode: mode)
    case .scalingFactor(let factor):
      try await store.setMirrorScalingFactorAsync(displayId: id, factor: factor)
    case .fps(let fps):
      guard fps <= Int(max(1, display.maxFps)) else { throw InvalidControlValue() }
      try await store.setMirrorTargetFpsAsync(displayId: id, fps: UInt32(fps))
    case .volume(let volume):
      try await store.setMirrorVolumeAsync(displayId: id, volume: volume)
    case .muted(let muted):
      try await store.setMirrorMutedAsync(displayId: id, muted: muted)
    case .enabled, .mode, .mirrorTarget:
      throw InvalidControlValue()
    }
  }

  private func setStandalone(_ target: BridgeStore.DisplayEditTarget, _ setting: DisplaySetting) async throws {
    let id = target.displayID
    guard let shown = target.wallpaperID else {
      throw WallpaperActionError(message: L("Choose a wallpaper for this display first."))
    }
    let wallpaper = try installedWallpaperID(shown)
    switch setting {
    case .scalingMode(let mode):
      try await store.setScalingModeAsync(wallpaperId: wallpaper, displayId: id, mode: mode, keepingOpenOptions: true)
    case .scalingFactor(let factor):
      try await store.saveDisplayScalingFactorAsync(factor, target: target)
    case .fps(let fps):
      let options = try await store.wallpaperOptionsSnapshotAsync(wallpaperId: wallpaper)
      try store.validateDisplayEditTarget(target)
      guard let row = options.displayConfigurations.first(where: { $0.displayId == id }),
        fps <= Int(max(1, row.maxFps))
      else { throw InvalidControlValue() }
      try await store.setTargetFpsAsync(wallpaperId: wallpaper, displayId: id, fps: UInt32(fps), keepingOpenOptions: true)
    case .volume(let volume):
      try await store.setDisplayVolumeAsync(wallpaperId: wallpaper, displayId: id, volume: volume, keepingOpenOptions: true)
    case .muted(let muted):
      try await store.setDisplayMutedAsync(wallpaperId: wallpaper, displayId: id, muted: muted, keepingOpenOptions: true)
    case .enabled, .mode, .mirrorTarget:
      throw InvalidControlValue()
    }
  }
}
