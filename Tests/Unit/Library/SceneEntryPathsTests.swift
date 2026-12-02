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

    /// The renderer replaces whatever follows the last dot of the entry's file name. Foundation's
    /// path extension is pickier: it refuses a space, a trailing dot or a text-direction mark and
    /// leaves such a name whole, which would send every check to files the renderer never opens.
    func testAnEntryLosesWhateverFollowsItsLastDotAsItDoesInTheRenderer() {
        for entry in ["scene.json ", "scene.v1 final", "scene.", "scene.\u{202E}json"] {
            let resolved = SceneEntryPaths.resolved(for: entry)
            XCTAssertEqual(resolved.package, "scene.pkg", "entry \(entry.debugDescription)")
            XCTAssertEqual(resolved.description, "scene.json", "entry \(entry.debugDescription)")
        }

        let dotted = SceneEntryPaths.resolved(for: "scene.json.")
        XCTAssertEqual(dotted.package, "scene.json.pkg")
        XCTAssertEqual(dotted.description, "scene.json.json")

        let nested = SceneEntryPaths.resolved(for: "scenes/main.")
        XCTAssertEqual(nested.package, "scenes/main.pkg")
        XCTAssertEqual(nested.description, "scenes/main.json")
    }

    /// Only a dot inside the file name starts an extension: not one that begins the name, and not
    /// one in a folder's name. A trailing slash is kept, since the renderer does not tidy the entry
    /// either and so finds nothing to open for it.
    func testOnlyADotInsideTheFileNameStartsAnExtension() {
        let hidden = SceneEntryPaths.resolved(for: ".scene")
        XCTAssertEqual(hidden.package, ".scene.pkg")
        XCTAssertEqual(hidden.description, ".scene.json")

        let versioned = SceneEntryPaths.resolved(for: "scenes.v2/main")
        XCTAssertEqual(versioned.package, "scenes.v2/main.pkg")
        XCTAssertEqual(versioned.description, "scenes.v2/main.json")

        let several = SceneEntryPaths.resolved(for: "my.scene.v2.json")
        XCTAssertEqual(several.package, "my.scene.v2.pkg")
        XCTAssertEqual(several.description, "my.scene.v2.json")

        let folder = SceneEntryPaths.resolved(for: "scene.json/")
        XCTAssertEqual(folder.package, "scene.json/.pkg")
        XCTAssertEqual(folder.description, "scene.json/.json")
    }
}
