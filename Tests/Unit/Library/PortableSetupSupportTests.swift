import Foundation
import XCTest

@testable import WallpaperMachine

final class PortableSetupSupportTests: XCTestCase {
    func testDisplaySlotAllocatorDeduplicatesAliasesAndMovesPrimaryFirst() {
        let targets = [
            SetupPackTargetDisplay(
                displayID: "secondary",
                displayUUID: "UUID-2",
                title: "LG UltraFine (2 - Secondary)",
                isPrimary: false,
                width: 3840,
                height: 2160
            ),
            SetupPackTargetDisplay(
                displayID: "primary",
                displayUUID: "UUID-1",
                title: "Built-in Retina Display (1 - Primary)",
                isPrimary: true,
                width: 3024,
                height: 1964
            ),
        ]
        var allocator = PortableDisplaySlotAllocator(targets: targets, maximumTitleLength: 128)
        let first = allocator.register(sourceKey: "UUID-2", fallbackName: "Side")
        let alias = allocator.register(sourceKey: "secondary", fallbackName: "Side")
        let second = allocator.register(sourceKey: "primary", fallbackName: "Main")
        XCTAssertEqual(first.slotID, "display-1")
        XCTAssertEqual(alias.slotID, "display-1")
        XCTAssertEqual(first.name, "LG UltraFine")
        XCTAssertEqual(second.slotID, "display-2")
        XCTAssertEqual(second.name, "Built-in Retina Display")

        var widgets: [DesktopWidget] = []
        var layouts = [
            WallpaperDisplayLayout(
                id: "l1",
                name: "Desk",
                assignments: [
                    WallpaperDisplayAssignment(displayID: first.slotID, displayTitle: first.name, wallpaperID: "100"),
                    WallpaperDisplayAssignment(displayID: second.slotID, displayTitle: second.name, wallpaperID: "200"),
                ],
                autoApplyOnConnect: false
            )
        ]
        let canonical = allocator.canonicalizePrimaryFirst(widgets: &widgets, layouts: &layouts)
        XCTAssertEqual(canonical.map(\.id), ["display-1", "display-2"])
        XCTAssertEqual(canonical.map(\.isPrimary), [true, false])
        XCTAssertEqual(layouts[0].assignments.map(\.displayID), ["display-2", "display-1"])
    }

    func testReadRegularFileRejectsSymlinksAndOversizedPayloads() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portable-codec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("real.json")
        try Data("{}".utf8).write(to: target)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        struct UnsafeErr: Error {}
        struct SizeErr: Error {}

        XCTAssertThrowsError(
            try PortableSetupCodec.readRegularFile(
                at: link, maximumBytes: 64, unsafeFileError: UnsafeErr.init, invalidSizeError: SizeErr.init
            )
        ) { error in
            XCTAssertTrue(error is UnsafeErr)
        }

        let large = root.appendingPathComponent("large.json")
        try Data(repeating: 0x61, count: 65).write(to: large)
        XCTAssertThrowsError(
            try PortableSetupCodec.readRegularFile(
                at: large, maximumBytes: 64, unsafeFileError: UnsafeErr.init, invalidSizeError: SizeErr.init
            )
        ) { error in
            XCTAssertTrue(error is SizeErr)
        }
    }

    func testValidateJSONTreeEnforcesDepthNodeCountAndFiniteNumbers() {
        struct LimitErr: Error {}
        var visited = 0
        XCTAssertNoThrow(
            try PortableSetupCodec.validateJSONTree(
                ["ok": [1, true, "text"]],
                maximumDepth: 4,
                maximumNodes: 10,
                visited: &visited,
                oversizedError: LimitErr.init
            )
        )

        var nanVisited = 0
        XCTAssertThrowsError(
            try PortableSetupCodec.validateJSONTree(
                ["bad": NSNumber(value: Double.infinity)],
                maximumDepth: 4,
                maximumNodes: 10,
                visited: &nanVisited,
                oversizedError: LimitErr.init
            )
        )
    }
}
