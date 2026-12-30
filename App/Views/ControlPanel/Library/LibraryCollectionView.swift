import AppKit

/// AppKit owns the scroll offset and moves the cached tile layers without laying out SwiftUI.
@MainActor
final class LibraryCollectionScrollView: NSScrollView {
  weak var owner: LibraryCollectionCoordinator?

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
  }

  override func layout() {
    super.layout()
    owner?.layoutViewport()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    owner?.windowChanged()
  }
}

@MainActor
final class LibraryCollectionView: NSCollectionView {
  weak var owner: LibraryCollectionCoordinator?
  private var pointerTracking: NSTrackingArea?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  /// AppKit can fit a reloaded collection to the clip width while realizing
  /// items or restoring focus. A horizontal strip owns its document width
  /// even between viewport layouts, or AppKit clamps its scroll origin to zero.
  override func setFrameSize(_ newSize: NSSize) {
    guard let layout = owner?.gridLayout, layout.geometry.isHorizontal,
      layout.geometry.isMeasured else {
      super.setFrameSize(newSize)
      return
    }
    let size = NSSize(width: layout.collectionViewContentSize.width, height: newSize.height)
    if size != frame.size { super.setFrameSize(size) }
  }

  override func updateTrackingAreas() {
    if let pointerTracking { removeTrackingArea(pointerTracking) }
    let tracking = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(tracking)
    pointerTracking = tracking
    super.updateTrackingAreas()
  }

  override func mouseMoved(with event: NSEvent) { owner?.pointerMoved(event.locationInWindow) }
  override func mouseEntered(with event: NSEvent) { owner?.pointerMoved(event.locationInWindow) }
  override func mouseExited(with event: NSEvent) { owner?.clearHover() }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if owner?.isUserScrolling == true { return bounds.contains(convert(point, from: superview)) ? self : nil }
    return super.hitTest(point)
  }

  override func scrollWheel(with event: NSEvent) {
    owner?.scrollWheel(event)
    // A mouse wheel may expose only vertical ticks. The filmstrip has one horizontal axis.
    if let owner, owner.gridLayout.geometry.isHorizontal,
      !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, event.scrollingDeltaY != 0 {
      owner.scroll(to: owner.scrollView.contentView.bounds.minX - event.scrollingDeltaY * 30)
      return
    }
    super.scrollWheel(with: event)
  }

  override func keyDown(with event: NSEvent) {
    if owner?.keyDown(event) != true { super.keyDown(with: event) }
  }

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { owner?.focusEntered() }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder()
    if accepted { owner?.focusLeft() }
    return accepted
  }
}
