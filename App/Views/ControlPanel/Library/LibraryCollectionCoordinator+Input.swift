import AppKit

extension LibraryCollectionCoordinator {
  /// Observes the pointer before child buttons handle it; it does not consume or delay events.
  /// A sweep starting over a check must still allow an ordinary check click to reach SwiftUI.
  func windowChanged() {
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    eventMonitor = nil
    guard scrollView.window != nil else {
      clearHover()
      hasPointerDown = false
      model.isPointerDown = false
      model.endSweep()
      return
    }
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.pointerEvent(event) }
      return event
    }
  }

  func viewportPoint(_ location: CGPoint) -> CGPoint {
    let point = collection.convert(location, from: nil)
    let clip = scrollView.contentView.bounds
    return CGPoint(x: point.x - clip.minX, y: point.y - clip.minY)
  }

  func pointerEvent(_ event: NSEvent) {
    guard event.window === scrollView.window else { return }
    let point = viewportPoint(event.locationInWindow)
    switch event.type {
    case .leftMouseDown:
      guard !isUserScrolling, CGRect(origin: .zero, size: model.geometry.viewport).contains(point) else {
        model.lastClick = nil
        model.endKeyboardRange()
        return
      }
      hasPointerDown = true
      model.isPointerDown = true
      if let index = model.geometry.index(at: point, count: rows.count) {
        focus(rows[index].id, byKeyboard: false)
        scrollView.window?.makeFirstResponder(collection)
      } else {
        model.lastClick = nil
      }
      model.sweepPressed(at: point, modifiers: event.modifierFlags)
    case .rightMouseDown:
      model.lastClick = nil
      model.endKeyboardRange()
    case .leftMouseDragged:
      if hasPointerDown { model.sweepMoved(to: point) }
    case .leftMouseUp:
      if hasPointerDown {
        hasPointerDown = false
        model.isPointerDown = false
        model.endSweep()
      }
    default: break
    }
  }

  func pointerMoved(_ location: CGPoint) {
    guard !isUserScrolling else { return }
    let point = viewportPoint(location)
    let id = model.geometry.index(at: point, count: rows.count).map { rows[$0].id }
    guard id != hoveredID else { return }
    clearHover()
    hoveredID = id
    if let id {
      item(for: id)?.tile.isHovering = true
      model.pointerEntered(id)
    }
  }

  func clearHover() {
    guard let id = hoveredID else { return }
    hoveredID = nil
    item(for: id)?.tile.isHovering = false
    model.pointerLeft(id)
  }

  func setUserScrolling(_ scrolling: Bool) {
    guard scrolling != isUserScrolling else { return }
    isUserScrolling = scrolling
    if scrolling {
      clearHover()
    } else if let window = scrollView.window, window.isKeyWindow {
      pointerMoved(window.mouseLocationOutsideOfEventStream)
    }
  }

  func scrollWheel(_ event: NSEvent) {
    model.lastClick = nil
    let phases = event.phase.union(event.momentumPhase)
    if !phases.isDisjoint(with: [.began, .changed]) {
      setUserScrolling(true)
    } else if !phases.isDisjoint(with: [.ended, .cancelled]) {
      setUserScrolling(false)
    }
  }

  private func displayedIndex(for id: String) -> Int? {
    guard let index = model.gridIndex()[id], rows.indices.contains(index), rows[index].id == id else { return nil }
    return index
  }

  func item(for id: String) -> LibraryCollectionItem? {
    guard let index = displayedIndex(for: id) else { return nil }
    return collection.item(at: IndexPath(item: index, section: 0)) as? LibraryCollectionItem
  }

  func focus(_ id: String, byKeyboard: Bool) {
    lastFocusedID = id
    if let previous = model.focusedID, previous != id {
      item(for: previous)?.tile.isFocused = false
      model.focusChanged(previous, isFocused: false, byKeyboard: byKeyboard)
    }
    model.focusChanged(id, isFocused: true, byKeyboard: byKeyboard)
    item(for: id)?.tile.isFocused = true
  }

  func focusEntered() {
    // Returning from the search field restores the same wallpaper. With no remembered
    // focus, start in the current viewport instead of jumping to the top of the Library.
    let order = model.gridIndex()
    let remembered = (model.focusedID ?? lastFocusedID).flatMap { order[$0] }
    let index = remembered ?? model.tilesOnScreen.compactMap { order[$0] }.min() ?? 0
    guard rows.indices.contains(index), order[rows[index].id] == index else { return }
    let id = rows[index].id
    focus(id, byKeyboard: NSApp.currentEvent?.type == .keyDown)
    // Moving a partially visible tile during a click would move it out from under the pointer.
    if !hasPointerDown { revealFocusedTile(id) }
  }

  /// Recycled cells only exist near the viewport. Scroll to the ID before restoring its ring
  /// and announcing focus, including when an order change has moved it to another row.
  @discardableResult
  func revealFocusedTile(_ id: String, announce: Bool = true) -> Bool {
    guard let index = displayedIndex(for: id), gridLayout.geometry.isMeasured else { return false }
    if let target = gridLayout.geometry.offsetToShow(index: index, in: scrollView.contentView.bounds) {
      scroll(to: target)
    }
    collection.layoutSubtreeIfNeeded()
    guard gridLayout.geometry.frame(ofIndex: index).intersects(scrollView.contentView.bounds) else { return false }
    if let item = item(for: id) {
      item.tile.isFocused = true
      if announce { NSAccessibility.post(element: item.view, notification: .focusedUIElementChanged) }
    }
    return true
  }

  func focusLeft() {
    model.endKeyboardRange()
    model.lastClick = nil
    guard let id = model.focusedID else { return }
    item(for: id)?.tile.isFocused = false
    model.focusChanged(id, isFocused: false, byKeyboard: false)
  }

  @discardableResult
  func keyDown(_ event: NSEvent) -> Bool {
    model.lastClick = nil
    // A wheel scroll need not move keyboard focus. Reveal a single target before acting
    // on it, while a checked batch keeps its current viewport and hidden-count warning.
    if event.keyCode == 51 || event.keyCode == 117 {
      if model.selection.isEmpty, let id = model.focusedID, !revealFocusedTile(id, announce: false) { return false }
      return model.deleteSelectionOrFocused()
    }
    if event.modifierFlags.contains(.command) {
      if event.charactersIgnoringModifiers?.lowercased() == "a" {
        model.selectAllVisible()
        return true
      }
      switch event.keyCode {
      // Command-Return applies the focused wallpaper, which a double click does with the pointer.
      // Return alone still chooses it for the inspector.
      case 36, 76:
        guard let id = model.focusedID, revealFocusedTile(id, announce: false) else { return false }
        model.activate(id)
        return true
      default: return false
      }
    }
    switch event.keyCode {
    case 53: return model.escape()
    case 36, 49, 76:
      guard let id = model.focusedID, revealFocusedTile(id, announce: false) else { return false }
      model.tileActivated(id)
      return true
    default: break
    }
    let move: TileGridLayout.Move
    switch event.keyCode {
    case 123: move = .left
    case 124: move = .right
    case 125: move = .down
    case 126: move = .up
    case 115: move = .first
    case 119: move = .last
    default: return false
    }
    guard !rows.isEmpty else { return true }
    let current = model.focusedID.flatMap { displayedIndex(for: $0) }
    let extendsSelection = event.modifierFlags.contains(.shift)
    let target: Int
    if let current {
      guard let next = TileGridLayout.destination(
        from: current, move, columns: gridLayout.geometry.columns, count: rows.count)
      else { return true }
      target = next
    } else {
      // A live filter or rescan can remove the focused row without moving first responder.
      // Wait for explicit navigation before establishing a new target. The first arrow
      // should land on a visible result even when there is only one left.
      let order = model.gridIndex()
      switch move {
      case .first: target = 0
      case .last: target = rows.count - 1
      default: target = model.tilesOnScreen.compactMap { order[$0] }.min() ?? 0
      }
    }
    guard rows.indices.contains(target), displayedIndex(for: rows[target].id) == target else { return true }
    let previousID = rows[current ?? target].id
    let targetID = rows[target].id
    focus(targetID, byKeyboard: true)
    if extendsSelection {
      model.extendSelectionByKeyboard(from: previousID, to: targetID)
    } else {
      model.endKeyboardRange()
      // In the filmstrip the fitted image follows intentional single-step navigation.
      // A range, a modified key or explicit batch mode keeps the inspector in place.
      if gridLayout.geometry.isHorizontal, event.keyCode == 123 || event.keyCode == 124,
        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
        !model.isSelecting {
        model.select(targetID)
      }
    }
    revealFocusedTile(targetID)
    return true
  }
}
