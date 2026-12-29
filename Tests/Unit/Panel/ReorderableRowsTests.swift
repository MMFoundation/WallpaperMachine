import AppKit
import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class ReorderableRowsTests: XCTestCase {
  fileprivate struct Item: Identifiable {
    let id: String
  }

  private typealias Rows = ReorderableRows<Item, Color>

  func testADropShowsItsOrderUntilTheListItselfChanges() {
    let items = ["a", "b", "c"].map(Item.init)
    XCTAssertEqual(Rows.arranged(items, by: nil).map(\.id), ["a", "b", "c"])
    XCTAssertEqual(Rows.arranged(items, by: ["c", "gone", "a", "b"]).map(\.id), ["c", "a", "b"], "a stored id with no row")
    XCTAssertEqual(Rows.arranged(items, by: ["b", "a"]).map(\.id), ["a", "b", "c"], "a row was added meanwhile")
  }

  /// Rows of 40, 90 and 40 points: a row passes another when its edge crosses that one's middle.
  func testTheOthersMakeRoomForADraggedRowWhichStaysInsideTheList() {
    var drag = ReorderDrag(
      rows: ["a", "b", "c"], heights: [40, 90, 40], index: 0, expected: ["a", "gone", "b", "c"], grab: 10, pointer: 110)
    XCTAssertEqual(drag.offset(of: "a", listTop: 100), 0)
    XCTAssertEqual(drag.order, drag.expected, "let go where it was")
    drag.pointer = 154
    XCTAssertEqual(drag.landing(listTop: 100), 0, "its bottom is at 84, the middle of b at 85")
    drag.pointer = 156
    XCTAssertEqual(drag.landing(listTop: 100), 1)
    XCTAssertEqual(drag.landing(listTop: 0), 2, "the page scrolled under the pointer")
    drag.target = 1
    XCTAssertEqual(drag.order, ["gone", "b", "a", "c"])
    XCTAssertEqual(["a", "b", "c"].map { drag.offset(of: $0, listTop: 100) }, [46, -40, 0])
    XCTAssertEqual(drag.slots, [90, 40, 40], "the lines lie between the rows as they are now")
    drag.pointer = 900
    XCTAssertEqual(drag.offset(of: "a", listTop: 100), 130, "no further than the end of the list")

    var up = ReorderDrag(
      rows: ["a", "b", "c"], heights: [40, 90, 40], index: 2, expected: ["a", "gone", "b", "c"], grab: 0, pointer: 0)
    up.target = up.landing(listTop: 0)
    XCTAssertEqual(up.order, ["c", "a", "gone", "b"])
    XCTAssertEqual(["a", "b", "c"].map { up.offset(of: $0, listTop: 0) }, [40, 40, -130])
  }

  /// A search leaves out rows: the dropped one lands beside the row it was let go at.
  func testADropAmongSomeOfTheRowsKeepsTheOthersInTheStoredOrder() {
    var drag = ReorderDrag(
      rows: ["b", "c"], heights: [40, 40], index: 1, expected: ["a", "gone", "b", "c"], grab: 0, pointer: 0)
    drag.target = 0
    XCTAssertEqual(drag.order, ["a", "gone", "c", "b"])
  }

  /// The rows of a lazy list change places themselves, also when one was added or removed meanwhile.
  func testALazyListLaysTheDraggedRowWhereItWouldLand() {
    let items = ["a", "b", "c"].map(Item.init)
    var drag = ReorderDrag(
      rows: ["a", "b", "c"], heights: [40, 40, 40], index: 0, expected: ["a", "b", "c"], grab: 0, pointer: 0)
    drag.target = 2
    XCTAssertEqual(Rows.arranged(items, during: nil).map(\.id), ["a", "b", "c"])
    XCTAssertEqual(Rows.arranged(items, during: drag).map(\.id), ["b", "c", "a"])
    XCTAssertEqual(Rows.arranged(Array(items.prefix(2)), during: drag).map(\.id), ["b", "a"], "c was removed")
    XCTAssertEqual(Rows.arranged(Array(items.dropFirst()), during: drag).map(\.id), ["b", "c"], "a was removed")
  }

  /// Every pointer move asks for the landing place and each row's offset, so neither may grow with
  /// the square of the list.
  func testALongListAnswersAPointerMoveQuickly() {
    let rows = (0..<10_000).map(String.init)
    var drag = ReorderDrag(
      rows: rows, heights: Array(repeating: 36, count: rows.count), index: 0, expected: rows, grab: 0, pointer: 180_000)
    let time = ContinuousClock().measure {
      drag.target = drag.landing(listTop: 0)
      XCTAssertEqual(rows.reduce(0) { $0 + drag.offset(of: $1, listTop: 0) }, 0)
    }
    XCTAssertEqual(drag.target, 5_000)
    XCTAssertLessThan(time, .seconds(1))
  }

  @Observable
  fileprivate final class List {
    var items: [Item]
    var drops: [[String]] = []
    var isEnabled = true

    init(_ ids: [String] = ["a", "b", "c"]) { items = ids.map(Item.init) }
  }

  private struct ListView: View {
    let list: List
    var rowHeight: CGFloat?

    var body: some View {
      ScrollView {
        ReorderableRows(
          items: list.items, order: list.items.map(\.id), isEnabled: list.isEnabled, rowHeight: rowHeight
        ) { _, order, _ in
          list.drops.append(order)
          return Task {}
        } row: { _ in
          Color.clear.frame(height: 40).contentShape(Rectangle())
        }
      }
      .frame(width: 200)
    }
  }

  /// The row under the pointer can leave the list, such as a widget another Mac removed: the drag ends
  /// without a drop, and the next one works.
  func testADragWhoseRowLeavesTheListEndsAndTheNextOneWorks() async throws {
    for rowHeight in [nil, 40] as [CGFloat?] {
      let kind = rowHeight == nil ? "eager" : "lazy"
      let list = List()
      let window = try RowDragWindow(ListView(list: list, rowHeight: rowHeight), size: NSSize(width: 200, height: 200))
      defer { window.close() }
      try await window.settle()

      try await window.drag(from: 20, to: 110)
      try await window.send(.leftMouseUp, y: 110)
      XCTAssertEqual(list.drops, [["b", "c", "a"]], "the events reach the rows, \(kind)")

      try await window.drag(from: 20, to: 70)
      list.items.removeFirst()
      try await window.settle(.milliseconds(10))
      // The removed row is still fading out and still takes these.
      try await window.send(.leftMouseDragged, y: 90, settling: .milliseconds(10))
      try await window.send(.leftMouseDragged, y: 70, settling: .milliseconds(10))
      try await window.send(.leftMouseUp, y: 70)
      XCTAssertEqual(list.drops.count, 1, "a row that is gone is not dropped, nor is the next one, \(kind)")

      try await window.drag(from: 20, to: 70)
      try await window.send(.leftMouseUp, y: 70)
      XCTAssertEqual(list.drops.last, ["c", "b"], "the next drag is its own, \(kind)")
      XCTAssertEqual(list.drops.count, 2, kind)
    }
  }

  /// A wallpaper that comes back to the library adds a row, and the places the drag counts in are gone.
  func testADragEndsWithoutADropWhenARowIsAddedAndTheNextOneWorks() async throws {
    for rowHeight in [nil, 40] as [CGFloat?] {
      let kind = rowHeight == nil ? "eager" : "lazy"
      let list = List()
      let window = try RowDragWindow(ListView(list: list, rowHeight: rowHeight), size: NSSize(width: 200, height: 200))
      defer { window.close() }
      try await window.settle()

      try await window.drag(from: 20, to: 70)
      list.items.insert(Item(id: "new"), at: 1)
      try await window.settle()
      try await window.send(.leftMouseDragged, y: 110)
      try await window.send(.leftMouseUp, y: 110)
      XCTAssertEqual(list.drops, [], "let go in a list with other places, \(kind)")

      try await window.drag(from: 20, to: 70)
      try await window.send(.leftMouseUp, y: 70)
      XCTAssertEqual(list.drops, [["new", "a", "b", "c"]], "the next drag is its own, \(kind)")
    }
  }

  /// Escape takes the drag back, as it does for a dragged file, and so does turning the dragging off,
  /// such as by choosing Shuffle with the keyboard.
  func testEscapeOrTurningDraggingOffEndsADragWithoutADropAndTheNextOneWorks() async throws {
    let readsKey = ReorderScroller.isEscapeDown
    defer { ReorderScroller.isEscapeDown = readsKey }
    ReorderScroller.isEscapeDown = { false }
    for rowHeight in [nil, 40] as [CGFloat?] {
      for escapes in [true, false] {
        let kind = "\(rowHeight == nil ? "eager" : "lazy"), \(escapes ? "Escape" : "turned off")"
        let list = List()
        let window = try RowDragWindow(
          ListView(list: list, rowHeight: rowHeight), size: NSSize(width: 200, height: 200))
        defer { window.close() }
        try await window.settle()

        try await window.drag(from: 20, to: 70)
        if escapes { ReorderScroller.isEscapeDown = { true } } else { list.isEnabled = false }
        try await window.settle()
        ReorderScroller.isEscapeDown = { false }
        try await window.send(.leftMouseDragged, y: 110)
        try await window.send(.leftMouseUp, y: 110)
        XCTAssertEqual(list.drops, [], kind)

        list.isEnabled = true
        try await window.settle()
        try await window.drag(from: 20, to: 70)
        try await window.send(.leftMouseUp, y: 70)
        XCTAssertEqual(list.drops, [["b", "a", "c"]], "the next drag is its own, \(kind)")
      }
    }
  }

  /// The page scrolls so far under a drag that a lazy list discards the row's first place.
  func testADragGoesOnWhenALazyListScrollsFarAway() async throws {
    let list = List((0..<500).map(String.init))
    let window = try RowDragWindow(ListView(list: list, rowHeight: 40), size: NSSize(width: 200, height: 200))
    defer { window.close() }
    try await window.settle()
    try await window.drag(from: 20, to: 100)
    let scroll = try XCTUnwrap(window.scrollView)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 8_000))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await window.settle()
    try await window.send(.leftMouseDragged, y: 101)
    try await window.send(.leftMouseUp, y: 101)
    let order = try XCTUnwrap(list.drops.last)
    XCTAssertEqual(list.drops.count, 1)
    XCTAssertEqual(Double(try XCTUnwrap(order.firstIndex(of: "0"))), 202, accuracy: 1)
    XCTAssertEqual(order.filter { $0 != "0" }, (1..<500).map(String.init), "the others keep their order")
  }
}

/// Sends mouse events to a view. SwiftUI takes them only in a window that is ordered in, so this one is
/// transparent and below the desktop.
@MainActor
final class RowDragWindow<Content: View> {
  private final class Host: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  let view: NSView
  private let window: NSWindow

  init(_ content: Content, size: NSSize) throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
    let scale = max(1, screen.backingScaleFactor)
    window = WebStillWindow.make(
      pixels: CGSize(width: size.width * scale, height: size.height * scale), on: screen)
    view = Host(rootView: content)
    window.contentView = view
    window.orderFrontRegardless()
  }

  func close() {
    window.orderOut(nil)
    window.contentView = nil
    window.close()
  }

  var scrollView: NSScrollView? {
    func find(in view: NSView) -> NSScrollView? {
      view as? NSScrollView ?? view.subviews.lazy.compactMap { find(in: $0) }.first
    }
    return find(in: view)
  }

  /// The middle of an element, from the window's top left.
  func middle(of element: AccessibilityElement) -> CGPoint {
    let point = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
    return CGPoint(x: point.x, y: view.frame.height - point.y)
  }

  func settle(_ time: Duration = .milliseconds(100)) async throws {
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: time)
  }

  func send(
    _ type: NSEvent.EventType, x: CGFloat = 100, y: CGFloat, settling time: Duration = .milliseconds(100)
  ) async throws {
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: view.frame.height - y), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    window.sendEvent(event)
    try await settle(time)
  }

  /// Presses at `start` and drags to `end`, without letting go.
  func drag(x: CGFloat = 100, from start: CGFloat, to end: CGFloat) async throws {
    // A press right after a drop is not picked up.
    try await Task.sleep(for: .milliseconds(200))
    try await send(.leftMouseDown, x: x, y: start)
    try await send(.leftMouseDragged, x: x, y: start + (end > start ? 10 : -10))
    try await send(.leftMouseDragged, x: x, y: end)
  }
}
