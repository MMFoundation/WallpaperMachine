import AppKit
import Foundation
import SwiftUI

/// Clicks, ticks and the batch actions on the ticked wallpapers.
extension InstalledBrowserModel {
  // MARK: What is selected

  /// The ticked wallpapers that are still installed, in the order they were ticked. A wallpaper
  /// that left the library is not counted or sent, whether or not `pruneSelection()` has run.
  var selectedIDs: [String] {
    _ = controller.libraryRows
    return selection.ids.filter { controller.libraryRowsCache.row(id: $0) != nil }
  }

  func isChecked(_ id: String) -> Bool { selection.contains(id) }

  /// Visibility here means membership in the filtered result, including rows scrolled offscreen.
  func hiddenCount(among ids: [String]) -> Int {
    guard !ids.isEmpty else { return 0 }
    let positions = gridIndex()
    return ids.reduce(0) { $0 + (positions[$1] == nil ? 1 : 0) }
  }

  static func selectionSummary(count: Int, hidden: Int) -> String {
    hidden > 0 ? L("\(count) selected, \(hidden) hidden") : L("\(count) selected")
  }

  func keepVisibleSelection() {
    let positions = gridIndex()
    interruptInteraction()
    selection.prune { positions[$0] != nil }
    if selection.isEmpty { newCollectionName = nil }
  }

  /// A new list or input context must not complete a previous gesture.
  func interruptInteraction() {
    lastClick = nil
    endKeyboardRange()
    endSweep()
  }

  /// Drops members that left the library, and the anchor with them. The page runs it whenever the
  /// library changes, and as it appears.
  func pruneSelection() {
    _ = controller.libraryRows
    selection.prune { controller.libraryRowsCache.row(id: $0) != nil }
  }

  // MARK: Clicks

  /// A click on a tile, as the tile's gesture reports it: how many clicks it is is worked out here
  /// from the clicks before it, since no SwiftUI gesture says it. `modifiers` are the keys held.
  func tileClicked(_ id: String, modifiers: NSEvent.ModifierFlags) {
    let plain = modifiers.intersection([.command, .control, .shift, .option]).isEmpty
      && !isSelecting && !swallowsClick && sweep?.isPainting != true
    if !plain { lastClick = nil }
    tileClicked(id, clickCount: plain ? clickCount(for: id) : 1, modifiers: modifiers)
  }

  /// The count of the click on `id` just made: 2 for a click that follows another on the same tile
  /// within the system's double-click time, else 1. A third click starts over, as a single one.
  func clickCount(for id: String) -> Int {
    let now = clock()
    if let last = lastClick, last.id == id,
      (0...doubleClickInterval()).contains(now.timeIntervalSince(last.time))
    {
      lastClick = nil
      return 2
    }
    lastClick = (id, now)
    return 1
  }

  /// A click on a tile. A plain click chooses the wallpaper for the inspector and applies
  /// nothing; the second click of a double click applies it; a modifier or selection mode ticks
  /// it. The click that ends a sweep is swallowed: the press already did its work.
  func tileClicked(_ id: String, clickCount: Int, modifiers: NSEvent.ModifierFlags) {
    if swallowsClick || sweep?.isPainting == true {
      swallowsClick = false
      return
    }
    switch LibraryTileClick.resolve(
      clickCount: clickCount, modifiers: modifiers, isSelecting: isSelecting)
    {
    case .select:
      endKeyboardRange()
      select(id)
    case .activate:
      endKeyboardRange()
      activate(id)
    case .toggle:
      endKeyboardRange()
      selection.toggle(id)
    case .extendRange:
      endKeyboardRange()
      selection.toggle(id, range: true, visible: visibleIDs)
    }
  }

  /// Return or Space on the focused tile: a click with no modifiers.
  func tileActivated(_ id: String) {
    lastClick = nil
    tileClicked(id, clickCount: 0, modifiers: [])
  }

  /// Extends or contracts a contiguous range selection via Shift+Arrow (or Shift+Home/End) in
  /// grid order. Keeps the anchor fixed across consecutive Shift+Arrow presses so reversing
  /// direction shrinks the range cleanly without losing earlier ticks.
  func extendSelectionByKeyboard(from fromID: String?, to toID: String) {
    lastClick = nil
    let visible = visibleIDs
    guard visible.contains(toID) else { return }
    let resolvedAnchor: String
    let base: LibrarySelection
    if let active = keyboardRange,
      active.lastSelection == selection,
      active.order == visible,
      visible.contains(active.anchor)
    {
      resolvedAnchor = active.anchor
      base = active.base
    } else if let fromID, visible.contains(fromID) {
      resolvedAnchor = fromID
      base = selection
    } else if let existingAnchor = selection.anchor, visible.contains(existingAnchor) {
      resolvedAnchor = existingAnchor
      base = selection
    } else {
      resolvedAnchor = toID
      base = selection
    }
    selection.selectRange(from: resolvedAnchor, to: toID, in: visible, over: base)
    keyboardRange = KeyboardRange(anchor: resolvedAnchor, base: base, lastSelection: selection, order: visible)
  }

  /// Ends an uninterrupted keyboard range gesture (on plain focus movement or selection reset).
  func endKeyboardRange() { keyboardRange = nil }

  /// The check on a tile: ticks or unticks it, never extends a range. A check held long enough to
  /// start a sweep has already ticked its tile, and the click that ends the press is swallowed.
  func toggleChecked(_ id: String) {
    lastClick = nil
    if swallowsClick || sweep?.isPainting == true {
      swallowsClick = false
      return
    }
    endKeyboardRange()
    selection.toggle(id)
  }

  @discardableResult
  func select(_ id: String) -> Task<Void, Never> {
    // The bridge selection slot coalesces these in the order requested. Dropping duplicates
    // by wallpaper ID here would lose the last A when reversing quickly from A to B to A.
    controller.launch { [controller] in
      try await controller.select(id)
    }
  }

  @discardableResult
  func activate(_ id: String) -> Task<Void, Never> {
    controller.launch(PanelActionCoordinator.key("activate", id: id)) { [controller] in
      try await controller.activate(id)
    }
  }

  @discardableResult
  func toggleFavorite(_ id: String) -> Task<Void, Never> {
    lastClick = nil
    return controller.launch(PanelActionCoordinator.key("favorite", id: id)) { [controller] in
      try await controller.toggleFavorite(id)
    }
  }

  // MARK: Selection mode

  /// Whether selection controls show Done and leave selection in one click: either selection mode
  /// is on, or tiles are ticked (for example via ⌘A or ⌘-click).
  var hasActiveSelectionMode: Bool { isSelecting || !selection.isEmpty }

  /// The Select button. Leaves selection mode and clears any ticked wallpapers in one click while
  /// either is active; otherwise enters selection mode.
  func toggleSelecting() {
    interruptInteraction()
    if hasActiveSelectionMode {
      isSelecting = false
      selection.clear()
      newCollectionName = nil
    } else {
      isSelecting = true
    }
  }

  /// Select all ticks every tile on screen, not the ones a filter hides.
  func selectAllVisible() {
    interruptInteraction()
    selection.selectAll(visible: visibleIDs)
  }

  /// Clear: unticks everything and stays in selection mode.
  func clearSelection() {
    interruptInteraction()
    selection.clear()
    newCollectionName = nil
  }

  /// Escape on the grid: ends a sweep, else cancels a collection name being typed, else leaves
  /// selection mode with the selection. Returns whether it did anything, so a press with nothing
  /// to do goes on to whatever else wants it.
  @discardableResult
  func escape() -> Bool {
    lastClick = nil
    if sweep != nil {
      endSweep()
      return true
    }
    if newCollectionName != nil {
      newCollectionName = nil
      return true
    }
    guard isSelecting || !selection.isEmpty else { return false }
    selection.clear()
    endKeyboardRange()
    isSelecting = false
    return true
  }

  // MARK: Batch actions

  /// Tells VoiceOver what a playlist menu did; the menu's own tick shows it.
  func announceMembership(count: Int, added: Bool, name: String) {
    announce(added ? Self.addedNotice(count: count, name: name) : Self.removedNotice(count: count, name: name))
  }

  /// Whether every ticked wallpaper is a favorite already, which makes the favorite tool the one
  /// that takes them out.
  var selectionIsAllFavorites: Bool {
    let ids = selectedIDs
    return !ids.isEmpty && ids.allSatisfy(controller.favoriteIDs.contains)
  }

  /// Makes the ticked wallpapers favorites, or, when they all are, none of them. The hearts on
  /// the tiles show the result; the selection stays.
  @discardableResult
  func favoriteSelection() -> Task<Void, Never>? {
    let ids = selectedIDs
    guard !ids.isEmpty else { return nil }
    let makesFavorites = !selectionIsAllFavorites
    return controller.launch(PanelActionCoordinator.key("favoriteMany")) { [controller] in
      try await controller.setFavorite(makesFavorites, ids: ids)
    }
  }

  /// Whether Move to Trash can run now: not while the renderer is busy applying something, and not
  /// twice at once.
  var canTrash: Bool {
    !controller.isStoreBusy && !controller.isBusy(PanelActionCoordinator.key("deleteMany"))
  }

  /// Moves the ticked wallpapers to the Trash, after the confirmation sheet names how many.
  @discardableResult
  func trashSelection() -> Task<Void, Never>? { trash(selectedIDs) }

  /// Delete or Backspace on the grid: the ticked wallpapers if any are ticked (whether or not the
  /// focused tile is one of them), else the focused tile. Returns whether the key was taken.
  func deleteSelectionOrFocused() -> Bool {
    // Between a rescan and the view pruning its checks, an entire batch can have vanished.
    // Never redirect that Delete keystroke to an unrelated focused wallpaper.
    if !selection.isEmpty { return trashSelection() != nil }
    guard let focusedID, gridIndex()[focusedID] != nil else { return false }
    return trash([focusedID]) != nil
  }

  private func trash(_ ids: [String]) -> Task<Void, Never>? {
    guard !ids.isEmpty, canTrash else { return nil }
    return controller.launch(PanelActionCoordinator.key("deleteMany")) { [controller] in
      try await controller.deleteMany(ids)
    }
  }

  /// Update N wallpapers: downloads the new versions the Workshop has.
  @discardableResult
  func updateAll() -> Task<Void, Never> {
    controller.launch(PanelActionCoordinator.key("workshopUpdateAll")) { [controller] in
      try await controller.updateAllWorkshopItems()
    }
  }

  @discardableResult
  func performWorkshopUpdateAction(for row: LibraryRow) -> Task<Void, Never>? {
    let id = row.id
    switch controller.workshopUpdateNotice(for: id)?.action {
    case .update, .resume:
      return controller.launch(PanelActionCoordinator.key("workshopUpdate", id: id)) { [controller] in
        try await controller.updateWorkshopItem(id: id)
      }
    case .continueSetup:
      controller.downloads.openDialog(for: id)
    case .showInDownloads:
      controller.downloads.showDownloads()
    case nil:
      break
    }
    return nil
  }

  /// Refresh library: reads everything again and rescans.
  @discardableResult
  func refreshLibrary() -> Task<Void, Never> {
    controller.launch(PanelActionCoordinator.key("refresh")) { [controller] in
      let before = Set(controller.libraryRows.map(\.id))
      try await controller.refresh()
      let after = Set(controller.libraryRows.map(\.id))
      // A rescan that found nothing new looks like nothing happened unless it says so.
      self.say(
        Self.refreshNotice(added: after.subtracting(before).count, removed: before.subtracting(after).count))
    }
  }

  private static func refreshNotice(added: Int, removed: Int) -> String {
    added == 0 && removed == 0
      ? L("Your library is up to date.")
      : L("Library refreshed: \(added) added, \(removed) removed.")
  }

  // MARK: Collections

  /// Whether a collection change is under way, which holds the collection controls: one of the
  /// bar's own, or a rename or delete from the filters panel, which the bar's tools wait for as well.
  var isChangingCollection: Bool {
    let keys = [
      PanelActionCoordinator.key("collectionAdd"), PanelActionCoordinator.key("collectionRemove"),
      CollectionEditorModel.createKey, CollectionEditorModel.renameKey,
      CollectionEditorModel.deleteKey,
    ]
    return keys.contains { controller.isBusy($0) }
  }

  /// The longest collection name the store takes; the field stops there, as the web panel's did.
  static let collectionNameLimit = 128

  /// Adds the ticked wallpapers to `collection` and says how many. The selection stays.
  @discardableResult
  func addSelection(to collection: CollectionRow) -> Task<Void, Never>? {
    let ids = selectedIDs
    guard !ids.isEmpty else { return nil }
    return controller.launch(PanelActionCoordinator.key("collectionAdd")) { [controller] in
      let count = try await controller.addToCollection(collection.id, wallpaperIDs: ids)
      self.say(count == 0 ? L("No changes to “\(collection.name)”.") : Self.addedNotice(count: count, name: collection.name))
    }
  }

  /// Begins typing the name of a new collection made from the ticked wallpapers. The window has one
  /// collection name field at a time, so the filters panel's closes (and the panel's, opening, closes
  /// this one: `CollectionEditorModel`).
  func beginNewCollection() {
    guard !selection.isEmpty else { return }
    controller.shell.collectionEditor.cancel()
    newCollectionName = ""
  }

  func setNewCollectionName(_ name: String) {
    guard newCollectionName != nil else { return }
    newCollectionName = String(name.prefix(Self.collectionNameLimit))
  }

  func cancelNewCollection() { newCollectionName = nil }

  /// Makes the collection from the ticked wallpapers. A blank name does nothing, and the field
  /// stays for another try; a name the store refuses reaches the banner and leaves the field too.
  @discardableResult
  func createCollectionFromSelection() -> Task<Void, Never>? {
    guard let name = newCollectionName?.trimmingCharacters(in: .whitespacesAndNewlines),
      !name.isEmpty
    else { return nil }
    let ids = selectedIDs
    guard !ids.isEmpty else { return nil }
    let typed = newCollectionName
    return controller.launch(PanelActionCoordinator.key("collectionCreate")) { [controller] in
      let created = try await controller.createCollection(name: name, wallpaperIDs: ids)
      // The field closes only if it is still the one that was submitted.
      if self.newCollectionName == typed { self.newCollectionName = nil }
      self.say(Self.addedNotice(count: ids.count, name: created.name))
    }
  }

  /// Whether Remove from the shown collection has anyone to remove: some ticked wallpaper is in it.
  var canRemoveSelectionFromCollection: Bool {
    guard let collection = shownCollection else { return false }
    let members = Set(collection.wallpaperIDs)
    return selection.ids.contains(where: members.contains) && !isChangingCollection
  }

  /// Takes the ticked wallpapers out of the collection on show.
  @discardableResult
  func removeSelectionFromShownCollection() -> Task<Void, Never>? {
    guard let collection = shownCollection else { return nil }
    let ids = selection.ids
    guard !ids.isEmpty else { return nil }
    return controller.launch(PanelActionCoordinator.key("collectionRemove")) { [controller] in
      let count = try await controller.removeFromCollection(collection.id, wallpaperIDs: ids)
      self.say(count == 0 ? L("No changes to “\(collection.name)”.") : Self.removedNotice(count: count, name: collection.name))
    }
  }

  private static func addedNotice(count: Int, name: String) -> String {
    count == 1
      ? L("Added 1 wallpaper to “\(name)”.") : L("Added \(count) wallpapers to “\(name)”.")
  }

  private static func removedNotice(count: Int, name: String) -> String {
    count == 1
      ? L("Removed 1 wallpaper from “\(name)”.")
      : L("Removed \(count) wallpapers from “\(name)”.")
  }

  /// Shows `text` in the bar under the grid for five seconds, and has VoiceOver read it.
  func say(_ text: String) {
    notice = text
    announce(text)
    noticeTask?.cancel()
    noticeTask = Task { [weak self] in
      guard let sleep = self?.sleep else { return }
      do { try await sleep(.seconds(5)) } catch { return }
      self?.notice = nil
    }
  }
}
