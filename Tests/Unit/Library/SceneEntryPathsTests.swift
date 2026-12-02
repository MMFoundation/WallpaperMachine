import XCTest
@testable import WallpaperMachine

final class SceneEntryPathsTests: XCTestCase {
    func testAnEntryResolvesToItsPackageAndSceneFile() {
        let standard = SceneEntryPaths.resolved(for: "scene.json")
        XCTAssertEqual(standard.package, "scene.pkg")
        XCTAssertEqual(standard.description, "scene.json")

        let renamed = SceneEntryPaths.resolved(for: "custom.json")
        XCTAssertEqual(renamed.package, "custom.pkg")
        XCTAssertEqual(renamed.description, "custom.json")

        let extensionless = SceneEntryPaths.resolved(for: "main")
        XCTAssertEqual(extensionless.package, "main.pkg")
        XCTAssertEqual(extensionless.description, "main.json")

        let missing = SceneEntryPaths.resolved(for: "")
        XCTAssertEqual(missing.package, "scene.pkg")
        XCTAssertEqual(missing.description, "scene.json")

        let nested = SceneEntryPaths.resolved(for: "scenes/main.json")
        XCTAssertEqual(nested.package, "scenes/main.pkg")
        XCTAssertEqual(nested.description, "scenes/main.json")
    }
}
