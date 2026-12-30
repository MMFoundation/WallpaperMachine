import AppKit
import Foundation

/// The Installed grid's animated previews, played one of two ways.
///
/// By default every tile on screen plays its animation, as the Workshop's grid does:
/// `LivePreviewScheduler` keeps the books, at most six animations load at once and in grid order, and
/// a tile that scrolls away, a hidden window and leaving the page release their animation. A
/// preview that is a single picture, or over the animation budget, keeps its cover and is not asked
/// again by scrolling. Only the tiles on screen and those still holding an animation are looked at,
/// so a scroll through a large library never walks all of it.
///
/// With Settings › General › Play Library previews only on hover on, one tile plays: the one under
/// the pointer once it has rested there, or the one holding keyboard focus.
extension InstalledBrowserModel {
  // MARK: What the tiles read

  /// The animation the tile draws over its cover, nil while it shows the cover alone.
  func playingAnimation(for id: String) -> Data? {
    guard viewMode == .gallery else { return nil }
    if playsPreviewsOnHover {
      guard let livePreview, livePreview.id == id else { return nil }
      return livePreview.data
    }
    return gridAnimations[id]
  }

  // MARK: The setting

  /// The setting changed (or was reset): what the old way played is released and the new way
  /// starts from what the grid shows now.
  func previewModeChanged() {
    let onHover = PanelPreferences.playsLibraryPreviewsOnHover(in: controller.defaults)
    guard onHover != playsPreviewsOnHover else { return }
    playsPreviewsOnHover = onHover
    if onHover {
      releaseGridPreviews(keepingTilesOnScreen: true)
    } else {
      liveTarget.reset()
    }
    retargetLivePreview()
    refreshGridPreviews()
  }

  // MARK: Every tile on screen

  /// A tile came into or left the grid's visible part.
  func tileVisibilityChanged(_ id: String, isOnScreen: Bool) {
    guard isOnScreen != tilesOnScreen.contains(id) else { return }
    if isOnScreen { tilesOnScreen.insert(id) } else { tilesOnScreen.remove(id) }
    refreshVisiblePreviews()
  }

  /// A native collection reports the visible set together, so a row crossing the viewport
  /// schedules previews once, rather than restarting the scheduler for every cell in the row.
  func tilesVisibilityChanged(_ ids: Set<String>) {
    guard ids != tilesOnScreen else { return }
    tilesOnScreen = ids
    refreshVisiblePreviews()
  }

  private func refreshVisiblePreviews() {
    if playsPreviewsOnHover {
      // Keyboard focus survives scrolling. Its animation should leave with its cell
      // and come back only after the cell is visible again.
      if let id = liveTarget.id, tilesOnScreen.contains(id) != (id == liveCandidate) {
        retargetLivePreview()
      }
    } else {
      refreshGridPreviews()
    }
  }

  /// The window hid or showed. A hidden window releases every animation and keeps the books, so
  /// showing it again plays the same tiles.
  func setGridHidden(_ hidden: Bool) {
    guard hidden != isGridHidden else { return }
    isGridHidden = hidden
    if hidden { releaseLivePreview() }
    refreshGridPreviews()
  }

  func setReducedMotion(_ reduced: Bool) {
    guard reduced != reducesPreviewMotion else { return }
    reducesPreviewMotion = reduced
    if reduced {
      releaseGridPreviews(keepingTilesOnScreen: true)
    }
    retargetLivePreview()
    refreshGridPreviews()
  }

  /// Leaving the page or switching to hover: every animation goes and the failed ones are
  /// forgotten. The tiles on screen are kept only when the grid stays (a switch of the setting).
  func releaseGridPreviews(keepingTilesOnScreen: Bool = false) {
    for task in gridPreviewTasks.values { task.cancel() }
    gridPreviewTasks = [:]
    gridSources = [:]
    failedGridSources = [:]
    gridAnimations.removeAll()
    gridPreviews.releaseAll()
    if !keepingTilesOnScreen { tilesOnScreen = [] }
  }

  /// Called on library changes only. Removed or replaced files no longer need a failure entry.
  func pruneFailedPreviews() {
    guard !failedGridSources.isEmpty else { return }
    _ = controller.libraryRows
    failedGridSources = failedGridSources.filter { id, source in
      controller.libraryRowsCache.row(id: id)?.animationSource == source
    }
  }

  /// Re-evaluates after the grid scrolled, the window hid or showed, or the list changed, then
  /// starts and stops the loads the scheduler decided.
  func refreshGridPreviews() {
    guard viewMode == .gallery, !reducesPreviewMotion, !playsPreviewsOnHover else { return }
    let index = gridIndex()
    // Keep only visible tiles and those still holding an animation in the scheduler.
    // Single-frame GIFs and WebPs can be numerous. Look up their failures by source
    // as they scroll back into view instead of revisiting them all on each scroll.
    let states = gridPreviews.states
    let kept = Set(
      states.keys.filter { id in
        guard states[id] != .failed, index[id] != nil, states[id] != .queued || tilesOnScreen.contains(id),
          let source = controller.libraryRowsCache.row(id: id)?.animationSource else { return false }
        return gridSources[id] == nil || gridSources[id] == source
      })
    if kept.count != states.count {
      // Release before scheduling the new version under the same ID. A late reader of the old
      // file is cancelled even if this tile never left the viewport.
      for id in states.keys where !kept.contains(id) {
        gridPreviewTasks.removeValue(forKey: id)?.cancel()
        gridSources[id] = nil
        if gridAnimations[id] != nil { gridAnimations[id] = nil }
      }
      gridPreviews.retire(keeping: kept)
    }
    let ids = tilesOnScreen.union(kept.filter { gridPreviews.isAttached($0) })
      .compactMap { id in index[id].map { (id, $0) } }
      .sorted { $0.1 < $1.1 }
      .map(\.0)
    let tiles = ids.map { id in
      let source = controller.libraryRowsCache.row(id: id)?.animationSource
      return LivePreviewScheduler.Tile(
        id: id, isOnScreen: tilesOnScreen.contains(id),
        hasAnimation: source != nil && failedGridSources[id] != source,
        // The cover is local and drawn at once; there is no still to wait for.
        hasStill: true)
    }
    gridPreviews.update(tiles: tiles, stillsSettled: true, isHidden: isGridHidden)
    // Released by key, not by the current tiles: a tile that left the list is detached too, and
    // its bytes must not outlive it.
    for id in Array(gridPreviewTasks.keys) where !gridPreviews.isAttached(id) {
      gridPreviewTasks.removeValue(forKey: id)?.cancel()
    }
    let released = gridAnimations.keys.filter { !gridPreviews.isAttached($0) }
    for id in released { gridAnimations[id] = nil }
    for id in ids where gridPreviews.isAttached(id) {
      guard gridPreviewTasks[id] == nil, gridAnimations[id] == nil,
        let source = controller.libraryRowsCache.row(id: id)?.animationSource
      else { continue }
      startGridPreview(id, source)
    }
  }

  /// Reading the current result first lets it invalidate the index if its IDs changed.
  func gridIndex() -> [String: Int] {
    let ids = visibleIDs
    if let gridOrder { return gridOrder }
    let index = Dictionary(
      ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    gridOrder = index
    return index
  }

  private func startGridPreview(_ id: String, _ source: PanelImageSource) {
    failedGridSources[id] = nil
    gridSources[id] = source
    gridPreviewTasks[id] = Task { [weak self] in
      guard let images = self?.controller.images else { return }
      let data = try? await images.animation(for: source)
      guard !Task.isCancelled, let self, self.gridSources[id] == source else { return }
      self.gridPreviewArrived(id, data: data)
    }
  }

  private func gridPreviewArrived(_ id: String, data: Data?) {
    gridPreviewTasks[id] = nil
    // A tile released while its animation was on the way takes nothing.
    guard gridPreviews.isAttached(id) else { return }
    if let data { gridAnimations[id] = data }
    else { failedGridSources[id] = gridSources[id] }
    gridPreviews.finish(id, loaded: data != nil)
    refreshGridPreviews()
  }

  // MARK: The hovered or focused tile

  /// The pointer came onto a tile. A held button (a selection drag) starts nothing.
  func pointerEntered(_ id: String) {
    liveTarget.pointerEntered(id, isButtonDown: isMouseButtonDown())
    retargetLivePreview()
  }

  func pointerLeft(_ id: String) {
    liveTarget.pointerLeft(id)
    retargetLivePreview()
  }

  /// A tile gained or lost focus. Only focus that came from a key plays; a click's does not.
  /// `byKeyboard` is nil to find out from the event being handled, which is what a view does.
  func focusChanged(_ id: String, isFocused: Bool, byKeyboard: Bool? = nil) {
    if isFocused {
      focusedID = id
    } else if focusedID == id {
      focusedID = nil
    }
    liveTarget.focusChanged(
      id, isFocused: isFocused, byKeyboard: byKeyboard ?? (NSApp.currentEvent?.type == .keyDown))
    retargetLivePreview()
  }

  /// Releases the hover animation and forgets the pointer and focus: the window lost focus or was
  /// hidden, the page changed, or the tile left the list.
  func releaseLivePreview() {
    liveTarget.reset()
    retargetLivePreview()
  }

  /// The list changed: a tile no longer shown stops playing, whichever way the previews play.
  func releaseLivePreviewIfHidden() {
    refreshGridPreviews()
    guard let id = livePreview?.id ?? liveCandidate else { return }
    if gridIndex()[id] == nil { releaseLivePreview() }
    else { retargetLivePreview() }
  }

  /// Makes the wanted tile the one that plays on hover: the old animation goes at once, and the
  /// new one loads only after the pointer or focus has rested for `LivePreviewTarget.dwell`.
  /// Nothing plays this way while a sweep is under way or while every tile on screen plays.
  func retargetLivePreview() {
    let enabled = viewMode == .gallery && !reducesPreviewMotion && !isGridHidden
    let candidate = enabled && sweep == nil && playsPreviewsOnHover ? liveTarget.id : nil
    let wanted = candidate.flatMap { scrollGrid == nil || tilesOnScreen.contains($0) ? $0 : nil }
    let source = wanted.flatMap { controller.libraryRow(id: $0)?.animationSource }
    guard wanted != liveCandidate || source != liveSource else { return }
    liveTask?.cancel()
    liveTask = nil
    liveCandidate = wanted
    liveSource = source
    livePreview = nil
    guard let wanted, let source else { return }
    liveTask = Task { [weak self] in
      guard let sleep = self?.sleep else { return }
      do { try await sleep(LivePreviewTarget.dwell) } catch { return }
      guard let images = self?.controller.images, self?.liveCandidate == wanted else { return }
      // A single picture, or one over the animation budget, keeps its still and is not retried.
      guard let data = try? await images.animation(for: source) else { return }
      guard !Task.isCancelled, let self, self.liveCandidate == wanted, self.liveSource == source else { return }
      self.livePreview = LivePreview(id: wanted, data: data)
    }
  }
}
