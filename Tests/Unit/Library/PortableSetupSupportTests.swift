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
        XCTAssertEqual(allocator.register(sourceKey: "UUID-2", fallbackName: "").slotID, "display-2")
        XCTAssertEqual(allocator.register(sourceKey: "primary", fallbackName: "").slotID, "display-1")
    }

    func testSetupPacksStripCustomShortcutBindingsOnExportAndWhenReadingOlderPacks() throws {
        let values = ["app:com.example.Editor", "shortcut:Private Routine", "media:playpause", "warm"]
        let preset = WallpaperPropertyPreset(
            id: UUID().uuidString, wallpaperID: "12345", name: "Desk",
            properties: values.enumerated().map { index, value in
                WallpaperPresetProperty(
                    id: "choice-\(index)", kind: "combo", value: .string(value),
                    usesDefault: index == 1, retainedPath: nil
                )
            }
        )
        let service = SetupPackService(supportRoot: FileManager.default.temporaryDirectory)
        let built = try service.buildDocument(from: SetupPackExportInput(verifiedWorkshopIDs: ["12345"], presets: [preset]))
        XCTAssertEqual(built.report.sanitization.strippedUserShortcutBindings, 2)
        XCTAssertFalse(built.report.notes.isEmpty)
        let raw = String(decoding: built.data, as: UTF8.self)
        XCTAssertFalse(raw.contains("com.example.Editor"))
        XCTAssertFalse(raw.contains("Private Routine"))

        let legacy = SetupPackDocument(
            presets: [WallpaperPresetDocument(preset: preset)], sanitization: SetupPackSanitizationSummary()
        )
        let preview = try service.preview(
            data: PortableSetupCodec.makeEncoder().encode(legacy), fileName: "legacy.wmpack",
            installedWallpaperIDs: [], connectedDisplays: []
        )
        let imported = try XCTUnwrap(preview.document.presets.first?.preset)
        XCTAssertEqual(imported, built.document.presets.first?.preset)
        XCTAssertEqual(imported.properties.map(\.usesDefault), [true, true, false, false])
        XCTAssertEqual(imported.properties.map(\.value), [.string(""), .string(""), .string("media:playpause"), .string("warm")])
        XCTAssertEqual(preview.notes, built.report.notes)
    }

    func testEachImportStartsWithFreshCountersAndIgnoresBracketsInEscapedStrings() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root, limits: .init(maximumJSONDepth: 6))
        let sync = SyncFolderService(supportRoot: root, limits: .init(maximumJSONDepth: 6))
        let invalid = Data(#"{"widgets":[[[[[[[]]]]]]]}"#.utf8)
        XCTAssertThrowsError(try pack.parseAndValidate(data: invalid))
        XCTAssertThrowsError(try sync.parseAndValidate(data: invalid))

        let name = #"Desk "quoted" [[[[[[[[[ {"#
        let encoder = PortableSetupCodec.makeEncoder()
        let packData = try encoder.encode(SetupPackDocument(name: name))
        let syncData = try encoder.encode(SyncFolderSnapshot(deviceName: name))
        XCTAssertEqual(try pack.parseAndValidate(data: packData).document.name, name)
        XCTAssertEqual(try sync.parseAndValidate(data: syncData).snapshot.deviceName, name)
    }

    func testDefaultFlagsCannotCarryExternalFileReferencesAcrossPortableFormats() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root)
        let sync = SyncFolderService(supportRoot: root)
        let encoder = PortableSetupCodec.makeEncoder()
        for kind in ["file", "directory", "texture"] {
            let property = WallpaperPresetProperty(
                id: "asset", kind: kind, value: .string("/Users/Example/private"), usesDefault: true, retainedPath: nil
            )
            let preset = WallpaperPropertyPreset(
                id: UUID().uuidString, wallpaperID: "12345", name: "Test", properties: [property]
            )
            let documents = [WallpaperPresetDocument(preset: preset)]
            let packData = try encoder.encode(SetupPackDocument(presets: documents))
            let syncData = try encoder.encode(SyncFolderSnapshot(presets: documents))
            XCTAssertThrowsError(try pack.parseAndValidate(data: packData), kind)
            XCTAssertThrowsError(try sync.parseAndValidate(data: syncData), kind)

            let exported = try pack.buildDocument(from: SetupPackExportInput(verifiedWorkshopIDs: ["12345"], presets: [preset]))
            XCTAssertEqual(exported.report.sanitization.strippedPresetPaths, 1)
            XCTAssertFalse(String(decoding: exported.data, as: UTF8.self).contains("/Users/Example/private"))
        }
    }

    func testReferenceLimitsIncludeImplicitLayoutAndCollectionItemsButCountDuplicatesOnce() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root, limits: .init(maximumWorkshopItems: 1, maximumDisplays: 1))
        let sync = SyncFolderService(supportRoot: root, limits: .init(maximumWorkshopItems: 1, maximumDisplays: 1))
        let encoder = PortableSetupCodec.makeEncoder()
        let items = [SetupPackWorkshopItem(id: "100")]
        let displays = [SetupPackDisplayDescriptor(id: "display-1", name: "Main")]
        let layout = WallpaperDisplayLayout(name: "Office", assignments: [
            WallpaperDisplayAssignment(displayID: "display-1", displayTitle: "Main", wallpaperID: "100"),
        ])
        var document = SetupPackDocument(displays: displays, workshopItems: items, layouts: [layout])
        var snapshot = SyncFolderSnapshot(displays: displays, workshopItems: items, layouts: [layout])
        XCTAssertNoThrow(try pack.parseAndValidate(data: encoder.encode(document)))
        XCTAssertNoThrow(try sync.parseAndValidate(data: encoder.encode(snapshot)))

        document.layouts[0].assignments[0].wallpaperID = "101"
        snapshot.collections = [WallpaperCollection(id: "col", name: "Favorites", wallpaperIDs: ["101"])]
        XCTAssertThrowsError(try pack.parseAndValidate(data: encoder.encode(document)))
        XCTAssertThrowsError(try sync.parseAndValidate(data: encoder.encode(snapshot)))

        document.layouts = [layout]
        document.layouts[0].assignments[0].displayID = "display-2"
        snapshot.collections = []
        snapshot.layouts = document.layouts
        XCTAssertThrowsError(try pack.parseAndValidate(data: encoder.encode(document)))
        XCTAssertThrowsError(try sync.parseAndValidate(data: encoder.encode(snapshot)))
    }

    func testRepeatedConnectedDisplayIDsResolveConsistentlyInSetupAndSyncPlans() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root)
        let sync = SyncFolderService(supportRoot: root)
        let targets = [SetupPackTargetDisplay(displayID: "primary", title: "Main", isPrimary: true),
                       SetupPackTargetDisplay(displayID: "primary", title: "Repeated", isPrimary: true)]
        let layout = WallpaperDisplayLayout(name: "Office", assignments: [
            WallpaperDisplayAssignment(displayID: "display-1", displayTitle: "Main", wallpaperID: "100"),
        ])
        let encoder = PortableSetupCodec.makeEncoder()
        let preview = try pack.preview(
            data: encoder.encode(SetupPackDocument(layouts: [layout])), fileName: "desk.wmpack",
            installedWallpaperIDs: [], connectedDisplays: targets
        )
        let plan = try pack.prepareImportPlan(preview: preview, options: .init(), connectedDisplays: targets)
        let local = SyncFolderLocalState(displays: targets)
        let pull = try sync.previewPull(
            data: encoder.encode(SyncFolderSnapshot(layouts: [layout])), folderURL: root, localState: local
        )
        let syncPlan = try sync.preparePullPlan(preview: pull, options: .init(), localState: local)
        XCTAssertEqual(plan.layouts.first?.assignments.first?.displayTitle, "Main")
        XCTAssertEqual(plan.layouts.first?.assignments, syncPlan.layouts?.layoutsToSave.first?.assignments)
    }

    func testPrimaryAssignmentWinsAnAutomaticCollisionButAnExplicitChoiceWinsOverPrimary() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root)
        let sync = SyncFolderService(supportRoot: root)
        let sources = [SetupPackDisplayDescriptor(id: "side", name: "Side"),
                       SetupPackDisplayDescriptor(id: "main", name: "Main", isPrimary: true)]
        let targets = [SetupPackTargetDisplay(displayID: "local", title: "Mac", isPrimary: true)]
        let layout = WallpaperDisplayLayout(name: "Office", assignments: [
            WallpaperDisplayAssignment(displayID: "side", displayTitle: "Side", wallpaperID: "100"),
            WallpaperDisplayAssignment(displayID: "main", displayTitle: "Main", wallpaperID: "200"),
        ])
        let encoder = PortableSetupCodec.makeEncoder()
        let preview = try pack.preview(
            data: encoder.encode(SetupPackDocument(displays: sources, layouts: [layout])),
            fileName: "office.wmpack", installedWallpaperIDs: [], connectedDisplays: targets
        )
        let automatic = try pack.prepareImportPlan(preview: preview, options: .init(), connectedDisplays: targets)
        XCTAssertEqual(automatic.layouts.first?.assignments.map(\.wallpaperID), ["200"])
        let explicit = try pack.prepareImportPlan(
            preview: preview, options: .init(displayMapping: ["side": "local"]), connectedDisplays: targets
        )
        XCTAssertEqual(explicit.layouts.first?.assignments.map(\.wallpaperID), ["100"])

        let local = SyncFolderLocalState(displays: targets, layouts: automatic.layouts)
        let pull = try sync.previewPull(
            data: encoder.encode(SyncFolderSnapshot(displays: sources, layouts: [layout])),
            folderURL: root, localState: local
        )
        XCTAssertEqual(pull.diff(for: .layouts).unchangedCount, 1)
        let syncPlan = try sync.preparePullPlan(preview: pull, options: .init(conflictStrategy: .replace), localState: local)
        XCTAssertEqual(syncPlan.layouts?.layoutsToSave.first?.assignments, automatic.layouts.first?.assignments)
    }

    func testWidgetWithoutAUsableScreenUUIDIsSkippedUnlessItCanUseTheMainDisplay() throws {
        let root = FileManager.default.temporaryDirectory
        let pack = SetupPackService(supportRoot: root)
        let targets = [
            SetupPackTargetDisplay(displayID: "primary", title: "Mac", isPrimary: true),
            SetupPackTargetDisplay(displayID: "secondary", title: "External"),
        ]
        var widget = DesktopWidget(kind: .time)
        widget.placement = .display(uuid: "slot", name: "External")
        let preview = try pack.preview(
            data: PortableSetupCodec.makeEncoder().encode(SetupPackDocument(widgets: [widget])),
            fileName: "widget.wmpack", installedWallpaperIDs: [], connectedDisplays: targets
        )
        let skipped = try pack.prepareImportPlan(preview: preview, options: .init(), connectedDisplays: targets)
        XCTAssertTrue(skipped.widgets.isEmpty)
        XCTAssertFalse(skipped.notes.isEmpty)
        let redirected = try pack.prepareImportPlan(
            preview: preview, options: .init(displayMapping: ["slot": "primary"]), connectedDisplays: targets
        )
        XCTAssertEqual(redirected.widgets.first?.placement, .main)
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

        let rules = PortableFileReadRules(
            maximumBytes: 64, unsafeFileError: UnsafeErr.init, invalidSizeError: SizeErr.init
        )
        XCTAssertThrowsError(try PortableSetupCodec.readRegularFile(at: link, rules: rules)) { error in
            XCTAssertTrue(error is UnsafeErr)
        }

        let large = root.appendingPathComponent("large.json")
        try Data(repeating: 0x61, count: 65).write(to: large)
        XCTAssertThrowsError(try PortableSetupCodec.readRegularFile(at: large, rules: rules)) { error in
            XCTAssertTrue(error is SizeErr)
        }
    }

    func testValidateJSONTreeEnforcesDepthNodeCountAndFiniteNumbers() {
        struct LimitErr: Error {}
        let limits = PortableJSONTreeLimits(maximumDepth: 4, maximumNodes: 10, oversizedError: LimitErr.init)
        XCTAssertNoThrow(
            try PortableSetupCodec.validateJSONTree(["ok": [1, true, "text"]], limits: limits)
        )
        XCTAssertThrowsError(
            try PortableSetupCodec.validateJSONTree(["bad": NSNumber(value: Double.infinity)], limits: limits)
        )
        XCTAssertNoThrow(try PortableSetupCodec.validateJSONTree([[[[1]]]], limits: limits))
        XCTAssertThrowsError(try PortableSetupCodec.validateJSONTree([[[[[1]]]]], limits: limits))
        XCTAssertNoThrow(try PortableSetupCodec.validateJSONTree([[1, 2, 3], [4, 5, 6, 7]], limits: limits))
        XCTAssertThrowsError(try PortableSetupCodec.validateJSONTree([[1, 2, 3], [4, 5, 6, 7, 8]], limits: limits))
    }
}
