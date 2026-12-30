import SwiftUI

/// The regular geometry shared by the Installed collection layout and press-and-sweep selection.
///
/// A point maps to a tile by arithmetic: columns follow `TileGridLayout`, the collection supplies
/// the cell size, and the native clip view supplies the scroll offset.
struct LibraryGridGeometry: Equatable {
  /// The gap between tiles and the room around the grid.
  static let spacing: CGFloat = 14
  static let insets = EdgeInsets(top: 12, leading: 20, bottom: 20, trailing: 20)
  /// The round controls in a tile's corners (check and heart), and the room around them. 24 points
  /// is about the web panel's 26-pixel minimum, a target a pointer finds without aiming.
  static let controlSize: CGFloat = 24
  static let controlInset: CGFloat = 6
  static let galleryAspect: CGFloat = 12 / 7
  static let stripAspect: CGFloat = 2.15

  var mode: LibraryViewMode = .gallery
  var itemCount = 0
  var isHorizontal: Bool { mode == .preview }
  var columnSpacing: CGFloat { isHorizontal ? 10 : Self.spacing }
  var rowSpacing: CGFloat { mode == .displays ? 3 : Self.spacing }
  var leadingInset: CGFloat { Self.insets.leading }
  var topInset: CGFloat { mode == .gallery ? Self.insets.top : 6 }

  /// The width the grid prefers its tiles at, as the panel's zoom sets it.
  var preferredTileWidth = TileGridLayout.preferredTileWidth
  /// The scroll view's own size.
  var viewport = CGSize.zero
  /// One drawn tile, caption included.
  var cellSize = CGSize.zero
  /// How far the content is scrolled.
  var offsetY: CGFloat = 0
  var offsetX: CGFloat = 0
  var contentWidth: CGFloat = 0
  var contentHeight: CGFloat = 0

  /// Whether a tile has been drawn and measured, which hit-testing waits for.
  var isMeasured: Bool { viewport.width > 0 && cellSize.width > 0 && cellSize.height > 0 }

  var columns: Int {
    switch mode {
    case .displays: return 1
    case .preview: return max(1, itemCount)
    case .gallery:
      let usable = viewport.width - Self.insets.leading - Self.insets.trailing
      // Keep three columns at normal zoom. Larger zoom steps may use two columns so that
      // zooming in still increases the artwork size beside an open inspector.
      if preferredTileWidth > 210, usable < preferredTileWidth * 3 + Self.spacing * 2 {
        return 2
      }
      return TileGridLayout.columnCount(forWidth: usable, spacing: Self.spacing,
                                        preferredWidth: preferredTileWidth)
    }
  }

  /// The farthest the content can scroll.
  var maxOffset: CGFloat {
    max(0, isHorizontal ? contentWidth - viewport.width : contentHeight - viewport.height)
  }

  var offset: CGFloat {
    get { isHorizontal ? offsetX : offsetY }
    set {
      if isHorizontal { offsetX = newValue } else { offsetY = newValue }
    }
  }

  func scrollPoint(_ value: CGFloat) -> CGPoint {
    isHorizontal ? CGPoint(x: value, y: 0) : CGPoint(x: 0, y: value)
  }

  /// The collection layout asks this in document coordinates. Pointer and sweep hit testing
  /// use the same frames translated by the clip view's origin.
  func offsetToShow(index: Int, in clip: CGRect, center: Bool = false) -> CGFloat? {
    let frame = frame(ofIndex: index)
    let start = isHorizontal ? frame.minX : frame.minY
    let end = isHorizontal ? frame.maxX : frame.maxY
    let lower = isHorizontal ? clip.minX : clip.minY
    let length = isHorizontal ? clip.width : clip.height
    if center { return (start + end - length) * 0.5 }
    if start < lower { return start }
    if end > lower + length { return end - length }
    return nil
  }

  /// The tile at `index`, in the scroll view's own coordinates (what is on screen).
  func frame(ofIndex index: Int) -> CGRect {
    let columns = max(1, columns)
    let (row, column) = index.quotientAndRemainder(dividingBy: columns)
    return CGRect(
      x: leadingInset + CGFloat(column) * (cellSize.width + columnSpacing) - offsetX,
      y: topInset + CGFloat(row) * (cellSize.height + rowSpacing) - offsetY,
      width: cellSize.width, height: cellSize.height)
  }

  /// The index of the tile at `point` (scroll view coordinates), nil in a gap, in the margin or
  /// past the last tile.
  func index(at point: CGPoint, count: Int) -> Int? {
    guard isMeasured, count > 0 else { return nil }
    let x = point.x + offsetX - leadingInset
    let y = point.y + offsetY - topInset
    guard x >= 0, y >= 0 else { return nil }
    let pitch = CGSize(
      width: cellSize.width + columnSpacing, height: cellSize.height + rowSpacing)
    let column = Int((x / pitch.width).rounded(.down))
    let row = Int((y / pitch.height).rounded(.down))
    let inColumn = x - CGFloat(column) * pitch.width
    let inRow = y - CGFloat(row) * pitch.height
    guard column < columns, inColumn < cellSize.width, inRow < cellSize.height else { return nil }
    let index = row * columns + column
    return index < count ? index : nil
  }

  /// Whether `point` is on a tile's check, the control a sweep that begins at once may start from.
  func isOnCheck(_ point: CGPoint, tileIndex: Int) -> Bool {
    let frame = frame(ofIndex: tileIndex)
    let reach = Self.controlInset + Self.controlSize
    if mode == .displays { return point.x <= frame.minX + reach + 2 }
    return point.x >= frame.minX && point.x <= frame.minX + reach + 2
      && point.y >= frame.minY && point.y <= frame.minY + reach + 2
  }

  /// Whether `point` is on a tile's heart, a press on which is a click on the heart and never the
  /// start of a sweep. The check is not excluded: starting a sweep from it is how a sweep that
  /// begins at once is made.
  func isOnHeart(_ point: CGPoint, tileIndex: Int) -> Bool {
    let frame = frame(ofIndex: tileIndex)
    let reach = Self.controlInset + Self.controlSize
    if mode == .displays { return point.x >= frame.maxX - reach - 2 }
    return point.x >= frame.maxX - reach - 2 && point.x <= frame.maxX && point.y >= frame.minY
      && point.y <= frame.minY + reach + 2
  }
}
