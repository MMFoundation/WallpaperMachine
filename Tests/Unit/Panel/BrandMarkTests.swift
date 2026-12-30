import AppKit
import XCTest

@testable import WallpaperMachine

/// The website logos of links: a missing image set would leave a link without its mark, silently.
final class BrandMarkTests: XCTestCase {
  func testEveryBrandHasALogoTheSizeOfALinkSymbol() throws {
    for brand in BrandMark.allCases {
      let image = try XCTUnwrap(NSImage(named: brand.rawValue), brand.rawValue)
      XCTAssertEqual(image.size, NSSize(width: 14, height: 14), brand.rawValue)
    }
  }
}
