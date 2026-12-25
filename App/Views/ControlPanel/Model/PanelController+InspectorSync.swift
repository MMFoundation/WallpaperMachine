import Foundation

/// Narrow snapshot of the exact inputs `reconcileInspectorContext()` consumes, so `@Observable`
/// wakeups caused by unrelated `appSnapshot`, `settingsSnapshot`, or `librarySnapshot` fields
/// (such as playback pause/resume, battery state, mute counts, or active-flag rotations) skip
/// redundant compatibility and asset probes.
struct InspectorObservedContext: Equatable {
  struct AssetInput: Equatable {
    let id: String
    let kind: BridgePropertyKind
    let path: String
    let filter: BridgeFileFilter?
  }

  let compatibility: WallpaperCompatibilityContext?
  let letterbox: PanelController.LetterboxContext?
  let letterboxStaged: LetterboxStagedFactor?
  let selectedWallpaperID: String?
  let workshopSelectedID: String?
  let libraryRefreshRevision: UInt64
  let optionsWallpaperID: String?
  let assetInputs: [AssetInput]
}

/// The side effects the web panel ran while it built each snapshot, made explicit.
///
/// Building a snapshot selected the compatibility and Black bars context, forgot a staged scale
/// factor that no longer held and measured chosen folders. Reading state from a SwiftUI body must
/// not mutate observable state, so the derived getters only read, and these effects run here: from
/// an observation of what they depend on, and from the end of an action that changes the draft. A
/// test calls `reconcileInspectorContext()` by hand at the point the page would have rebuilt.
extension PanelController {
  func inspectorObservedContext() -> InspectorObservedContext {
    let options = store.wallpaperOptionsSnapshot
    let assetInputs: [InspectorObservedContext.AssetInput] =
      options?.properties.compactMap { property in
        guard property.enabled,
          property.kind == .file || property.kind == .directory,
          case .string(let path) = property.value, !path.isEmpty
        else { return nil }
        return .init(
          id: property.id, kind: property.kind, path: path, filter: property.fileFilter)
      } ?? []
    let selected = isStarted && navigation.selection == .wallpaper ? selectedInstalledWallpaperID : nil
    return InspectorObservedContext(
      compatibility: compatibilityContext(),
      letterbox: letterboxContext(),
      letterboxStaged: letterboxStaged,
      selectedWallpaperID: store.appSnapshot.selectedWallpaperId,
      workshopSelectedID: selected,
      libraryRefreshRevision: store.libraryRefreshRevision,
      optionsWallpaperID: options?.wallpaperId,
      assetInputs: assetInputs)
  }

  /// Brings the stores that hold per-selection results in line with what is selected now.
  ///
  /// - The compatibility store drops a result (and cancels one still being read) when the selected
  ///   wallpaper, the target display, the display's frame rate, the library or the assets folder
  ///   changed under it.
  /// - A Black bars probe still running for another wallpaper is cancelled.
  /// - The scale factor the Black bars card staged is forgotten once it can no longer be the
  ///   unsaved part of the draft (applied, reverted, edited, or the selection or target moved):
  ///   a later unrelated edit must not bring the claim back.
  /// - The folders the open wallpaper's properties point at are measured once per path.
  func reconcileInspectorContext() {
    let observed = inspectorObservedContext()
    inspectorContextReconcileCount &+= 1
    let compatContext = observed.compatibility
    compatibility.select(compatContext)
    if let compatContext {
      store.compatibilityCache?.validateInBackground(
        wallpaperID: compatContext.wallpaperID,
        kind: compatContext.kind,
        libraryRevision: compatContext.libraryRevision)
    }
    letterbox.select(observed.selectedWallpaperID)
    workshop.updates.selectDetails(
      observed.workshopSelectedID,
      libraryRevision: observed.libraryRefreshRevision)
    forgetLetterboxStagedFactor(unlessHeldIn: observed.letterbox)
    if let options = store.wallpaperOptionsSnapshot { _ = measuredAssets(for: options) }
    lastObservedInspectorContext = inspectorObservedContext()
  }

  /// Keeps `reconcileInspectorContext()` running while the panel is started. An inspector starts it
  /// by reading its state. A second call does nothing, and a panel that was never started has no
  /// observation. The loop ends itself at the first change after the panel stopped, so `stop()` need
  /// not call `stopInspectorContextObservation()`, though it may.
  func startInspectorContextObservation() {
    guard isStarted, inspectorContextLoop == nil else { return }
    lastObservedInspectorContext = nil
    let loop = ObservationLoop(
      track: { [weak self] in self?.trackInspectorContext() },
      onChange: { [weak self] in
        guard let self else { return }
        guard self.isStarted else { return self.stopInspectorContextObservation() }
        guard self.inspectorObservedContext() != self.lastObservedInspectorContext else { return }
        self.reconcileInspectorContext()
      })
    inspectorContextLoop = loop
    loop.start()
    // The first read may come from a view update, which must not change state: reconcile later.
    Task { @MainActor [weak self] in
      guard let self, self.isStarted else { return }
      guard self.inspectorObservedContext() != self.lastObservedInspectorContext else { return }
      self.reconcileInspectorContext()
    }
  }

  /// Ends the observation.
  func stopInspectorContextObservation() {
    inspectorContextLoop?.stop()
    inspectorContextLoop = nil
    lastObservedInspectorContext = nil
  }

  /// What the context depends on, for the observation.
  private func trackInspectorContext() {
    _ = store.appSnapshot
    _ = store.librarySnapshot
    _ = store.wallpaperOptionsSnapshot
    _ = store.settingsSnapshot
    _ = store.libraryRefreshRevision
    _ = revisions.navigation
  }
}
