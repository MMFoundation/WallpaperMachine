import AppKit
import SwiftUI

/// Rows of a card that are dragged into another order: the row lifts and follows the pointer inside
/// the list, the others make room, and it settles where it is let go.
///
/// The new order is on show from the drop on, before it is saved. When the save fails or is refused
/// the rows go back to the stored order.
struct ReorderableRows<Item: Identifiable, Row: View>: View where Item.ID == String {
  /// The rows on show, which may leave out some of `order`.
  let items: [Item]
  /// The whole stored order.
  let order: [String]
  var isDivided = true
  var isEnabled = true
  /// The height every row has, for a list of thousands: only the rows near the screen are made.
  var rowHeight: CGFloat?
  /// Whether a row can be picked up; one with fields to edit cannot.
  var canMove: (Item) -> Bool = { _ in true }
  /// Saves the order after a drop. `expected` is the order the drag started from, so a list that
  /// changed meanwhile refuses it.
  let move: @MainActor (_ id: String, _ order: [String], _ expected: [String]) -> Task<Void, Never>
  /// `items` made again for an order that is being saved, for rows that say their place in it.
  var placed: (([String]) -> [Item])?
  @ViewBuilder let row: (Item) -> Row

  @Environment(\.panelTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var heights: [String: CGFloat] = [:]
  /// The top of the list in the window, kept up only during a drag: once a drag has read it, each
  /// change makes the list again, which a page that scrolls cannot afford.
  @State private var top: CGFloat = 0
  @State private var drag: ReorderDrag?
  /// The rows the list has now. One that was removed keeps its gesture, and the `items` it was made
  /// with, while it fades out.
  @State private var present: Set<String> = []
  /// The row dragged last, which stays above the others while it settles. In a lazy list it is drawn
  /// apart from them until it has.
  @State private var raised: String?
  /// The order of a drop that is being saved.
  @State private var pending: [String]?
  /// Turns false when a drag ends in any way, also one the system cancels without a drop.
  @GestureState private var isPressed = false
  /// Whether this press has dragged a row. It does not pick one up again when the rows change and end
  /// the drag.
  @State private var isSpent = false
  @State private var scroller = ReorderScroller()

  private var shown: [Item] {
    let rows = Self.arranged(items, by: pending)
    guard let pending, let placed = placed?(pending), placed.map(\.id) == rows.map(\.id) else { return rows }
    return placed
  }

  private var animation: Animation? { reduceMotion ? nil : .snappy(duration: 0.25) }

  var body: some View {
    let shown = shown
    Group {
      if let rowHeight { lazyRows(shown, height: rowHeight) } else { rows(shown) }
    }
    .background { ReorderScrollAnchor(scroller: scroller) }
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
      scroller.top = $0
      guard drag != nil else { return }
      top = $0
      retarget()
    }
    .animation(animation, value: shown.map(\.id))
    .onChange(of: items.map(\.id), initial: true) { _, ids in
      present = Set(ids)
      // Its places are those of the rows it began with.
      if let drag, drag.rows != ids { finish(drops: false) }
    }
    .onChange(of: isPressed) { _, pressed in
      guard !pressed else { return }
      finish(drops: false)
      isSpent = false
    }
    .onDisappear { scroller.stop() }
  }

  private func rows(_ shown: [Item]) -> some View {
    VStack(spacing: 0) {
      ForEach(shown) { item in
        let isDragged = drag?.id == item.id
        row(item)
          .frame(maxWidth: .infinity)
          .background { lift(isDragged) }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[item.id] = $0 }
          .offset(y: drag?.offset(of: item.id, listTop: top) ?? 0)
          // The dragged row keeps to the pointer while the others slide.
          .transaction { if isDragged { $0.animation = nil } }
          .zIndex(raised == item.id ? 1 : 0)
          // Ahead of the row's buttons, which still take a click that does not move.
          .highPriorityGesture(
            gesture(among: shown) { _ in item },
            including: isEnabled && pending == nil && shown.count > 1 && canMove(item) ? .all : .subviews)
      }
    }
    .background(alignment: .top) {
      if isDivided { dividers(between: drag?.slots ?? shown.map { heights[$0.id] ?? 0 }) }
    }
  }

  /// A lazy stack may discard a row whose place scrolls away, and with it a drag the row holds. So the
  /// list takes the drag, its rows really change places, and the dragged one is drawn over them.
  private func lazyRows(_ shown: [Item], height: CGFloat) -> some View {
    let rows = Self.arranged(shown, during: drag)
    return LazyVStack(spacing: 0) {
      ForEach(rows) { item in
        row(item)
          .frame(maxWidth: .infinity)
          .frame(height: height)
          .opacity(raised == item.id ? 0 : 1)
          .animation(nil, value: raised)
      }
    }
    .overlay(alignment: .top) {
      if let raised, let place = rows.firstIndex(where: { $0.id == raised }) {
        row(rows[place])
          .frame(maxWidth: .infinity)
          .frame(height: height)
          .background { lift(drag != nil) }
          .offset(y: drag?.position(listTop: top) ?? CGFloat(place) * height)
          .transaction { if drag != nil { $0.animation = nil } }
          .transition(.identity)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .highPriorityGesture(
      gesture(among: shown) { start in
        let place = Int(((start.y - scroller.top) / height).rounded(.down))
        guard shown.indices.contains(place), canMove(shown[place]) else { return nil }
        return shown[place]
      },
      including: isEnabled && pending == nil && shown.count > 1 ? .all : .subviews)
  }

  /// The card under a row that is lifted.
  private func lift(_ isLifted: Bool) -> some View {
    RoundedRectangle(cornerRadius: PanelCardSurface.cornerRadius, style: .continuous)
      .fill(theme.surface.card.color)
      .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
      .opacity(isLifted ? 1 : 0)
  }

  /// The lines belong to the places in the list, not to the rows, so they stay while rows move.
  private func dividers(between slots: [CGFloat]) -> some View {
    let edges = ReorderDrag.edges(of: slots)
    return ZStack(alignment: .top) {
      ForEach(Array(slots.indices.dropFirst()), id: \.self) { index in
        Rectangle().fill(theme.surface.divider.color).frame(height: 0.5).padding(.leading, 12)
          .offset(y: edges[index])
      }
    }
  }

  /// `picked` is the row a drag that starts at a point of the window takes.
  private func gesture(among shown: [Item], picked: @escaping (CGPoint) -> Item?) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .global)
      .updating($isPressed) { _, pressed, _ in pressed = true }
      .onChanged { value in
        if drag == nil {
          guard !isSpent, let item = picked(value.startLocation), present.contains(item.id) else { return }
          let ids = shown.map(\.id)
          guard let index = ids.firstIndex(of: item.id) else { return }
          let sizes = ids.map { rowHeight ?? heights[$0] ?? 0 }
          top = scroller.top
          let rowTop = scroller.top + sizes.prefix(index).reduce(0, +)
          raised = item.id
          isSpent = true
          withAnimation(animation) {
            drag = ReorderDrag(
              rows: ids, heights: sizes, index: index, expected: order, grab: value.startLocation.y - rowTop,
              pointer: value.startLocation.y)
          }
          scroller.start { finish(drops: false) }
        }
        scroller.event = NSApp.currentEvent
        drag?.pointer = value.location.y
        retarget()
      }
      .onEnded { _ in
        finish(drops: true)
        isSpent = false
      }
  }

  /// Slides the other rows to where the dragged one would land now.
  private func retarget() {
    guard let target = drag?.landing(listTop: top), target != drag?.target else { return }
    withAnimation(animation) { drag?.target = target }
  }

  private func finish(drops: Bool) {
    guard let drag else { return }
    scroller.stop()
    let moved = drag.order
    let saves = drops && moved != drag.expected
    withAnimation(animation) {
      self.drag = nil
      if saves { pending = moved }
    } completion: {
      if rowHeight != nil, self.drag == nil { raised = nil }
    }
    guard saves else { return }
    let save = move(drag.id, moved, drag.expected)
    Task {
      await save.value
      pending = nil
    }
  }

  /// `items` in the order of `ids`, or as they are when `ids` does not cover them.
  static func arranged(_ items: [Item], by ids: [String]?) -> [Item] {
    guard let ids else { return items }
    let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let arranged = ids.compactMap { byID[$0] }
    return arranged.count == items.count ? arranged : items
  }

  /// `items` as they would lie if the dragged row were let go now.
  static func arranged(_ items: [Item], during drag: ReorderDrag?) -> [Item] {
    guard let drag, let index = items.firstIndex(where: { $0.id == drag.id }) else { return items }
    var arranged = items
    let item = arranged.remove(at: index)
    arranged.insert(item, at: min(drag.target, arranged.count))
    return arranged
  }
}

/// A row on its way to another place. Heights and places are those of the list as the drag began.
struct ReorderDrag {
  let rows: [String]
  let heights: [CGFloat]
  let index: Int
  /// The stored order the drag started from.
  let expected: [String]
  /// How far below the row's top edge it was picked up.
  let grab: CGFloat
  /// The pointer's height in the window.
  var pointer: CGFloat
  /// The place the row would take now.
  var target: Int
  /// The rows' top edges and the last one's bottom, and each row's place: looked up on every pointer
  /// move, so they are worked out once.
  private let edges: [CGFloat]
  private let places: [String: Int]

  init(rows: [String], heights: [CGFloat], index: Int, expected: [String], grab: CGFloat, pointer: CGFloat) {
    self.rows = rows
    self.heights = heights
    self.index = index
    self.expected = expected
    self.grab = grab
    self.pointer = pointer
    target = index
    edges = Self.edges(of: heights)
    places = Dictionary(zip(rows, rows.indices), uniquingKeysWith: { first, _ in first })
  }

  static func edges(of heights: [CGFloat]) -> [CGFloat] {
    heights.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) }
  }

  var id: String { rows[index] }
  /// The whole stored order if the row were let go now.
  var order: [String] {
    target == index
      ? expected
      : PlaylistOrdering.reordered(expected, moving: id, relativeTo: rows[target], after: target > index)
  }

  /// The heights of the places as the rows would lie if the dragged one were let go now.
  var slots: [CGFloat] {
    var slots = heights
    slots.insert(slots.remove(at: index), at: target)
    return slots
  }

  /// The dragged row's top in the list, which it does not leave.
  func position(listTop: CGFloat) -> CGFloat {
    min(max(0, pointer - listTop - grab), edges[rows.count] - heights[index])
  }

  /// The place of the dragged row: past each row whose middle its edge has crossed.
  func landing(listTop: CGFloat) -> Int {
    let top = position(listTop: listTop)
    let bottom = top + heights[index]
    let middle = { (row: Int) in edges[row] + heights[row] / 2 }
    return index - (0..<index).count { top < middle($0) }
      + (index + 1..<rows.count).count { bottom > middle($0) }
  }

  /// How far a row is drawn from its place.
  func offset(of id: String, listTop: CGFloat) -> CGFloat {
    guard let row = places[id] else { return 0 }
    if row == index { return position(listTop: listTop) - edges[index] }
    if row < index, row >= target { return heights[index] }
    if row > index, row <= target { return -heights[index] }
    return 0
  }
}

/// Scrolls the page while a drag is held past its edge, as AppKit does for a dragged selection, and
/// ends the drag on Escape.
@MainActor
final class ReorderScroller {
  weak var view: NSView?
  /// The top of the list in the window, also while nothing is dragged.
  var top: CGFloat = 0
  /// The pointer's last event, repeated while it rests.
  var event: NSEvent?
  private var task: Task<Void, Never>?
  /// AppKit hands out no key events while the mouse button is held, so the key itself is read. Tests
  /// replace this.
  static var isEscapeDown: () -> Bool = { CGEventSource.keyState(.combinedSessionState, key: 53) }

  func start(cancel: @escaping @MainActor () -> Void) {
    task?.cancel()
    task = Task { [weak self] in
      while !Task.isCancelled {
        if Self.isEscapeDown() { return cancel() }
        if let self, let event, event.type == .leftMouseDragged { view?.autoscroll(with: event) }
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    event = nil
  }
}

/// The view `ReorderScroller` reaches the page's scroll view through.
private struct ReorderScrollAnchor: NSViewRepresentable {
  let scroller: ReorderScroller

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    scroller.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { scroller.view = view }
}
