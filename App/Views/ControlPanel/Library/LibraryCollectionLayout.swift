import AppKit

/// The same regular geometry used by press-and-sweep, with attributes only for requested rows.
/// Scrolling changes the clip view's origin; it never invalidates the collection's layout.
@MainActor
final class LibraryCollectionLayout: NSCollectionViewLayout {
  private(set) var geometry = LibraryGridGeometry()
  private(set) var itemCount = 0

  /// The two single-line captions a `WallpaperTile` draws under its art (its title and its kind),
  /// their 1-point gap, and the 7-point gap above them.
  static let captionHeight: CGFloat =
    PanelFont.calloutStrong.lineHeight + PanelFont.caption.lineHeight + 8

  static func stripWidth(_ preferredWidth: CGFloat) -> CGFloat {
    max(106, min(174, preferredWidth * 0.85)).rounded()
  }

  static func stripHeight(_ preferredWidth: CGFloat) -> CGFloat {
    ceil(stripWidth(preferredWidth) / LibraryGridGeometry.stripAspect) + PanelFont.calloutStrong.lineHeight + 21
  }

  @discardableResult
  func configure(viewport: CGSize, preferredWidth: CGFloat, count: Int, mode: LibraryViewMode = .gallery) -> Bool {
    var next = LibraryGridGeometry()
    next.viewport = viewport
    next.mode = mode
    next.itemCount = count
    next.preferredTileWidth = preferredWidth * 1.5
    let columns = next.columns
    let insets = LibraryGridGeometry.insets
    if next.isHorizontal {
      let width = Self.stripWidth(preferredWidth)
      next.cellSize = CGSize(width: width, height: max(1, viewport.height - next.topInset * 2))
      next.contentWidth = max(viewport.width, insets.leading + insets.trailing
        + CGFloat(count) * width + CGFloat(max(0, count - 1)) * next.columnSpacing)
      next.contentHeight = viewport.height
    } else {
      let width = max(0, (viewport.width - insets.leading - insets.trailing
        - CGFloat(columns - 1) * next.columnSpacing) / CGFloat(columns))
      let height = mode == .displays ? max(48, min(74, preferredWidth * 0.37).rounded())
        : width / LibraryGridGeometry.galleryAspect + Self.captionHeight
      next.cellSize = CGSize(width: width, height: height)
      let rowCount = (count + columns - 1) / columns
      next.contentWidth = viewport.width
      next.contentHeight = next.topInset + insets.bottom + CGFloat(rowCount) * height
        + CGFloat(max(0, rowCount - 1)) * next.rowSpacing
    }
    guard next != geometry || itemCount != count else { return false }
    geometry = next
    itemCount = count
    invalidateLayout()
    return true
  }

  override var collectionViewContentSize: CGSize {
    CGSize(width: geometry.contentWidth, height: geometry.contentHeight)
  }

  override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { false }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
    guard indexPath.section == 0, (0..<itemCount).contains(indexPath.item) else { return nil }
    let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
    attributes.frame = geometry.frame(ofIndex: indexPath.item)
    return attributes
  }

  override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
    guard geometry.isMeasured, itemCount > 0 else { return [] }
    let rect = rect.intersection(CGRect(origin: .zero, size: collectionViewContentSize))
    guard !rect.isEmpty else { return [] }
    let horizontal = geometry.isHorizontal
    let pitch = horizontal ? geometry.cellSize.width + geometry.columnSpacing
      : geometry.cellSize.height + geometry.rowSpacing
    let start = horizontal ? rect.minX - geometry.leadingInset : rect.minY - geometry.topInset
    let finish = horizontal ? rect.maxX - geometry.leadingInset : rect.maxY - geometry.topInset
    let stride = horizontal ? 1 : geometry.columns
    let first = min(itemCount, max(0, Int(floor(start / pitch))) * stride)
    let end = min(itemCount, max(0, Int(floor(finish / pitch)) + 1) * stride)
    return (first..<end).compactMap { index in
      let attributes = layoutAttributesForItem(at: IndexPath(item: index, section: 0))
      return attributes?.frame.intersects(rect) == true ? attributes : nil
    }
  }
}
