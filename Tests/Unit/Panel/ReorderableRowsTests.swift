import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class ReorderableRowsTests: XCTestCase {
  private struct Item: Identifiable {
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
}
