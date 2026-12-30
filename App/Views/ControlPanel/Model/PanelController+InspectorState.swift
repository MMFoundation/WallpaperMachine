import Foundation

/// What the inspector reads about the selected wallpaper's options and properties.
///
/// Everything here is derived on read from the stores and the panel's own overlay, and reads only
/// what it shows, so SwiftUI re-renders exactly when something it used changed. Nothing here
/// mutates observable state: the side effects the web panel ran while it built a snapshot (selecting
/// the compatibility and Black bars context, measuring a chosen folder) are
/// `reconcileInspectorContext()`'s, which an observation runs and a test calls by hand.
extension PanelController {
  /// The wallpaper the inspector shows: the selected one, when it is still installed.
  var selectedInstalledWallpaperID: String? {
    guard let id = store.appSnapshot.selectedWallpaperId,
      store.librarySnapshot.wallpapers.contains(where: { $0.id == id })
    else { return nil }
    return id
  }

  /// The options of `wallpaperID` as the inspector draws them, or nil while the bridge has not
  /// answered for it: the inspector shows "Loading wallpaper options…" until then.
  func inspectorOptions(for wallpaperID: String) -> InspectorOptions? {
    startInspectorContextObservation()
    guard let value = store.wallpaperOptionsSnapshot, value.wallpaperId == wallpaperID else {
      return nil
    }
    let settings = store.settingsSnapshot
    _ = store.webWallpaperDeliveryRevision
    _ = userShortcutsRevision
    var inputs = InspectorOptions.Inputs()
    inputs.titles = displayTitles.resolved()
    inputs.assets = assets(of: value)
    inputs.approvedShortcuts = effectiveApprovedUserShortcuts(for: wallpaperID)
    inputs.pathErrors = propertyPathErrors[wallpaperID] ?? [:]
    inputs.textDrafts = Dictionary(
      uniqueKeysWithValues: store.editorState.propertyTextDrafts
        .filter { $0.key.wallpaperID == wallpaperID }.map { ($0.key.fieldID, $0.value) })
    inputs.scalingDrafts = Set(store.editorState.scalingDrafts.keys.compactMap {
      $0.wallpaperID == wallpaperID ? $0.fieldID : nil
    })
    inputs.hasStagedDisplay = store.editorState.stagedDisplays.keys.contains { $0.wallpaperID == wallpaperID }
    inputs.pendingValues = pendingPropertyValues[wallpaperID] ?? [:]
    inputs.pendingEngineValues = pendingEngineOptionValues[wallpaperID] ?? [:]
    inputs.delivery = store.webWallpaperDeliveryStatus?()
    inputs.sceneMedia = store.sceneMediaAvailability?()
    // The displays macOS's own video player draws this wallpaper on, which cannot be moved.
    inputs.nativePlayerDisplays = Set(
      settings.videoBackends.filter { $0.wallpaperId == wallpaperID && $0.backend == "native" }
        .map(\.displayId))
    inputs.frameRateCeiling = FrameRateCeiling(settings)
    inputs.globalRenderScale = settings.preferredRenderScale
    inputs.globalSceneQuality = settings.sceneQuality
    inputs.isLocked = isInspectorLocked(for: wallpaperID)
    return InspectorOptions.make(value, inputs: inputs)
  }

  /// Whether the property controls of `wallpaperID` wait: a command is running or waiting, or the
  /// wallpaper is being applied or reverted. A property edit is itself a command, so this is on for
  /// the length of every edit; the web panel disabled the control being edited with the rest, which
  /// dropped its keyboard focus, so the inspector keeps the control that is being edited enabled and
  /// locks the others.
  func isInspectorLocked(for wallpaperID: String) -> Bool {
    // An automatic assignment reads committed settings and never edits this
    // form. Disabling its focused text field would end editing and commit it.
    (isStoreBusy && !store.isBackgroundPlaybackChange) || isBusy(InspectorAction.apply(wallpaperID))
      || isBusy(InspectorAction.revert(wallpaperID))
  }

  // MARK: Text drafts

  /// A property's text as typed and not yet committed, or nil when there is none.
  func propertyTextDraft(_ propertyID: String, in wallpaperID: String) -> String? {
    store.editorState.propertyTextDrafts[.init(wallpaperID: wallpaperID, fieldID: propertyID)]
  }

  /// Keeps what the user is typing into a text property, on every keystroke. The text is a draft
  /// the wallpaper's Modified mark, the footer sentence, Apply and Revert, presets and Restore all
  /// already count; it reaches the bridge when committed (`commitProperty`: Return or leaving the
  /// field) or when Apply changes sends it. The panel's view state leaves drafts out on purpose: a
  /// draft restored against a library that changed in between could deliver a stale value.
  func setPropertyText(_ text: String, property propertyID: String, in wallpaperID: String) {
    store.editorState.setPropertyText(
      text, key: .init(wallpaperID: wallpaperID, fieldID: propertyID))
  }

  /// Return and blur can arrive together, or blur can be caused by the very action
  /// that consumes this field. Never append the old value after Revert or Restore.
  @discardableResult
  func commitPropertyText(_ propertyID: String, in wallpaperID: String) -> Task<Void, Never>? {
    guard let text = propertyTextDraft(propertyID, in: wallpaperID),
      !isBusy(InspectorAction.apply(wallpaperID)), !isBusy(InspectorAction.revert(wallpaperID)),
      !isBusy(InspectorAction.restoreProperty(wallpaperID, propertyID)),
      !isBusy(InspectorAction.restoreAll(wallpaperID)),
      store.applyingWallpaperID != wallpaperID, store.activatingWallpaperID != wallpaperID
    else { return nil }
    return launch(InspectorAction.property(wallpaperID, propertyID), policy: .latestWins) { [self] in
      guard propertyTextDraft(propertyID, in: wallpaperID) == text else { return }
      try await commitProperty(wallpaperID, property: propertyID, value: .string(value: text))
    }
  }

  /// Drops every text draft of the wallpaper (what Restore all defaults and Revert do first).
  func discardPropertyTextDrafts(of wallpaperID: String) {
    for key in store.editorState.propertyTextDrafts.keys where key.wallpaperID == wallpaperID {
      store.editorState.clearPropertyText(key)
    }
  }

  // MARK: Measured files and folders

  /// Match the real cache instead of retaining and comparing a second list of paths. A cache
  /// invalidation must still refill a selected folder when the options themselves are unchanged.
  var hasUnmeasuredAssets: Bool {
    guard let options = store.wallpaperOptionsSnapshot else { return false }
    let cached = propertyAssets[options.wallpaperId]
    return options.properties.contains { property in
      guard let input = AssetInput(property) else { return false }
      return !input.matches(cached?[property.id])
    }
  }

  private struct AssetInput {
    let path: String
    let directoryFilter: UserAssetFilter?

    init?(_ property: BridgePropertyDescriptor) {
      guard property.enabled, property.kind == .file || property.kind == .directory,
        case .string(let path) = property.value, !path.isEmpty
      else { return nil }
      self.path = path
      directoryFilter = property.kind == .directory ? PanelPropertyAsset.filter(for: property.fileFilter) : nil
    }

    func matches(_ asset: PanelPropertyAsset?) -> Bool {
      asset?.path == path && asset?.directoryFilter == directoryFilter
    }
  }

  /// Measure each enabled file or folder once per path and filter. A hidden folder is never read.
  func measuredAssets(for options: BridgeWallpaperOptionsSnapshot) -> [String: PanelPropertyAsset] {
    assets(of: options, remembering: true)
  }

  /// A read from a view never writes the cache. The inspector observation fills misses a turn later.
  private func assets(of options: BridgeWallpaperOptionsSnapshot, remembering: Bool = false)
    -> [String: PanelPropertyAsset]
  {
    var measured: [String: PanelPropertyAsset] = [:]
    for property in options.properties {
      guard let input = AssetInput(property) else { continue }
      if let cached = propertyAssets[options.wallpaperId]?[property.id], input.matches(cached) {
        measured[property.id] = cached
        continue
      }
      let asset = PanelPropertyAsset.measure(
        path: input.path, directory: input.directoryFilter != nil, filter: input.directoryFilter ?? .any)
      if remembering { propertyAssets[options.wallpaperId, default: [:]][property.id] = asset }
      measured[property.id] = asset
    }
    return measured
  }
}
