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
    var items = ["a", "b", "c"].map(Item.init)
    var drops: [[String]] = []
  }

  private struct ListView: View {
    let list: List

    var body: some View {
      ReorderableRows(items: list.items, order: list.items.map(\.id)) { _, order, _ in
        list.drops.append(order)
        return Task {}
      } row: { _ in
        Color.clear.frame(height: 40).contentShape(Rectangle())
      }
      .frame(width: 200)
      .frame(maxHeight: .infinity, alignment: .top)
    }
  }

  private final class Host: NSHostingView<ListView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  /// The row under the pointer can leave the list, such as a widget another Mac removed: the drag ends
  /// without a drop, and the next one works. SwiftUI takes mouse events only in a window that is
  /// ordered in, so this one is transparent and below the desktop.
  func testADragWhoseRowLeavesTheListEndsAndTheNextOneWorks() async throws {
    let list = List()
    let size = NSSize(width: 200, height: 200)
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
    let scale = max(1, screen.backingScaleFactor)
    let window = WebStillWindow.make(
      pixels: CGSize(width: size.width * scale, height: size.height * scale), on: screen)
    let host = Host(rootView: ListView(list: list))
    window.contentView = host
    window.orderFrontRegardless()
    defer {
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }
    @MainActor func settle(_ time: Duration = .milliseconds(100)) async throws {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: time)
    }
    @MainActor func send(
      _ type: NSEvent.EventType, y: CGFloat, settling time: Duration = .milliseconds(100)
    ) async throws {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: 100, y: size.height - y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
          eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
      window.sendEvent(event)
      try await settle(time)
    }
    @MainActor func drag(from start: CGFloat, to end: CGFloat) async throws {
      // A press right after a drop is not picked up.
      try await Task.sleep(for: .milliseconds(200))
      try await send(.leftMouseDown, y: start)
      try await send(.leftMouseDragged, y: start + (end > start ? 10 : -10))
      try await send(.leftMouseDragged, y: end)
    }
    try await settle()

    try await drag(from: 20, to: 110)
    try await send(.leftMouseUp, y: 110)
    XCTAssertEqual(list.drops, [["b", "c", "a"]], "the events reach the rows")

    try await drag(from: 20, to: 70)
    list.items.removeFirst()
    try await settle(.milliseconds(10))
    // The removed row is still fading out and still takes these.
    try await send(.leftMouseDragged, y: 90, settling: .milliseconds(10))
    try await send(.leftMouseDragged, y: 70, settling: .milliseconds(10))
    try await send(.leftMouseUp, y: 70)
    XCTAssertEqual(list.drops.count, 1, "a row that is gone is not dropped")

    try await drag(from: 20, to: 70)
    try await send(.leftMouseUp, y: 70)
    XCTAssertEqual(list.drops.last, ["c", "b"], "the next drag is its own")
    XCTAssertEqual(list.drops.count, 2)
  }
}
