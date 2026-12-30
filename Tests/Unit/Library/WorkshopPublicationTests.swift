import Foundation
import XCTest
@testable import WallpaperMachine

/// The copy on disk can change while a reviewed batch is downloading. These cases
/// exercise the real exclusive publish and exchange operations in an isolated library.
final class WorkshopPublicationTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    private let importer = WallpaperImportService()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func item(_ id: String, in staging: URL) -> URL {
        staging.appendingPathComponent("steamapps/workshop/content/431960/\(id)", isDirectory: true)
    }

    private func video(_ name: String, at folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = ["title": name, "type": "video", "file": "movie.mp4"]
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("project.json"))
        try Data(name.utf8).write(to: folder.appendingPathComponent("movie.mp4"))
    }

    private func installed(_ id: String) throws -> String {
        try String(contentsOf: library.appendingPathComponent("\(id)/movie.mp4"), encoding: .utf8)
    }

    private func preset(in staging: URL) throws {
        let dir = item("200", in: staging)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = #"{"title":"Preset","dependency":"100","preset":{}}"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("project.json"))
    }

    func testAJobThatLosesTheRaceDoesNotTakeOwnershipOfTheLocalCopy() async throws {
        let staging = root.appendingPathComponent("incoming")
        let source = item("321456", in: staging)
        try video("remote", at: source)
        try video("imported", at: library.appendingPathComponent("321456"))
        let skipped = try await importer.publishDownloadedItem(
            "321456", from: staging, into: library, replacing: false, requiresFreshBase: false)
        XCTAssertEqual(skipped, .skippedExisting)
        XCTAssertEqual(try installed("321456"), "imported")
        XCTAssertFalse(WorkshopOrigin.matches("321456", in: library))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let displaced = try await importer.publishDownloadedItem(
            "321456", from: staging, into: library, replacing: true, requiresFreshBase: true,
            requireWorkshopOriginForReplacement: true)
        XCTAssertEqual(displaced, .skippedExisting, "An older update cannot replace a different local installation.")
        XCTAssertEqual(try installed("321456"), "imported")
        let replaced = try await importer.publishDownloadedItem(
            "321456", from: staging, into: library, replacing: true, requiresFreshBase: true)
        XCTAssertEqual(replaced, .replaced)
        XCTAssertEqual(try installed("321456"), "remote")
    }

    func testTwoMissingOnlyTransfersReportExactlyOneInstallation() async throws {
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try video("first", at: item("812345", in: a))
        try video("second", at: item("812345", in: b))
        let other = WallpaperImportService()
        let destination = library
        async let first = importer.publishDownloadedItem(
            "812345", from: a, into: destination, replacing: false, requiresFreshBase: false)
        async let second = other.publishDownloadedItem(
            "812345", from: b, into: destination, replacing: false, requiresFreshBase: false)
        let results = try await [first, second]
        XCTAssertEqual(results.filter { $0 == .installed }.count, 1)
        XCTAssertEqual(results.filter { $0 == .skippedExisting }.count, 1)
        XCTAssertEqual(try installed("812345"), results[0] == .installed ? "first" : "second")
    }

    func testAReviewedPresetCanOnlyPublishItsCheckedBase() async throws {
        let staging = root.appendingPathComponent("changed")
        try preset(in: staging)
        try video("unexpected", at: item("100", in: staging))
        for allowed: Set<String> in [[], ["101"]] {
            do {
                _ = try await importer.publishDownloadedItem(
                    "200", from: staging, into: library, replacing: false, requiresFreshBase: false,
                    permittedPresetBases: allowed)
                XCTFail("Changing a dependency after review must not publish it.")
            } catch is WallpaperImportService.ImportError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("200").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: item("100", in: staging).path))
        }
        let result = try await importer.publishDownloadedItem(
            "200", from: staging, into: library, replacing: false, requiresFreshBase: false,
            permittedPresetBases: ["100"])
        XCTAssertEqual(result, .installed)
    }

    func testPresetUpdateRequiresRestagedBaseAndDoesNotReplaceIndependentBase() async throws {
        let staging = root.appendingPathComponent("update")
        try video("old base", at: library.appendingPathComponent("100"))
        try video("old preset", at: library.appendingPathComponent("200"))
        try preset(in: staging)
        let dependency = try await importer.presetBaseToDownload("200", in: staging, library: library, requiresFreshBase: true)
        XCTAssertEqual(dependency, "100")
        do {
            _ = try await importer.publishDownloadedItem(
                "200", from: staging, into: library, replacing: true, requiresFreshBase: true)
            XCTFail("An unverified installed base must not complete an update.")
        } catch is WallpaperImportService.ImportError {}
        XCTAssertEqual(try installed("200"), "old preset")
        try video("new base", at: item("100", in: staging))
        let resumed = try await importer.presetBaseToDownload("200", in: staging, library: library, requiresFreshBase: true)
        XCTAssertEqual(resumed, "100", "A resumed download still needs to verify the remote version.")
        let result = try await importer.publishDownloadedItem(
            "200", from: staging, into: library, replacing: true, requiresFreshBase: true)
        XCTAssertEqual(result, .replaced)
        XCTAssertEqual(try installed("200"), "new base")
        XCTAssertEqual(try installed("100"), "old base")
    }

    func testDownloadedPresetRejectsAnUnverifiedNumericBaseAndRefetchesAnInterruptedOne() async throws {
        let staging = root.appendingPathComponent("initial")
        try video("unrelated", at: library.appendingPathComponent("100"))
        try preset(in: staging)
        let local = try await importer.presetBaseToDownload("200", in: staging, library: library)
        XCTAssertEqual(local, "100")
        do {
            try await importer.importDownloadedItem("200", from: staging, into: library)
            XCTFail("A locally authored video must not be reused as a Workshop dependency.")
        } catch is WallpaperImportService.ImportError {}
        try FileManager.default.createDirectory(at: item("100", in: staging), withIntermediateDirectories: true)
        let interrupted = try await importer.presetBaseToDownload("200", in: staging, library: library)
        XCTAssertEqual(interrupted, "100")
        try video("actual base", at: item("100", in: staging))
        try await importer.importDownloadedItem("200", from: staging, into: library)
        XCTAssertEqual(try installed("200"), "actual base")
        XCTAssertEqual(try installed("100"), "unrelated")
    }
}
