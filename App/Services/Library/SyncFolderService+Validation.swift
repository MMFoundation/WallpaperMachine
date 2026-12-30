import Foundation

extension SyncFolderService {
    /// Parses and strictly validates raw `WallpaperMachineSync.json` bytes with
    /// `WallpaperBackupService`-grade hygiene.
    func parseAndValidate(data: Data) throws -> (snapshot: SyncFolderSnapshot, importWarnings: [String]) {
        let validated = try validatedContents(data: data)
        return (validated.document, validated.importWarnings)
    }

    func validatedContents(data: Data) throws -> ValidatedPortableSetup<SyncFolderSnapshot> {
        let rootObject = try parseValidatedRootJSON(from: data)
        try validateRawMetadata(rootObject["metadata"])
        try validateRawPlaylists(rootObject["playlists"])
        try validateRawVideoTrims(rootObject["videoTrims"])

        var snapshot = try decodeSnapshot(from: data)
        try validateSnapshotHeader(snapshot)
        try PortableSetupCodec.validateDisplayDescriptors(snapshot.displays, rules: displayValidationRules())
        try PortableSetupCodec.validateWorkshopItems(snapshot.workshopItems, rules: workshopValidationRules())
        try validateSnapshotFavorites(snapshot.favorites)
        try validateSnapshotCollections(snapshot.collections)
        try validateSnapshotMetadataAndPlaylists(snapshot)
        try validateSnapshotPresets(snapshot.presets)
        let downgraded = try validateSnapshotWidgets(&snapshot.widgets)
        try validateSnapshotLayouts(snapshot.layouts)
        try validateSnapshotVideoTrims(snapshot.videoTrims)
        // Keep the existing limit on all numeric references, including identifiers
        // outside the index. Only the explicit index describes Workshop origins.
        let items = Self.allReferencedWorkshopItems(in: snapshot)
        let displays = Self.allReferencedDisplays(in: snapshot)
        guard items.count <= limits.maximumWorkshopItems, displays.count <= limits.maximumDisplays
        else { throw oversizedError() }
        return ValidatedPortableSetup(
            document: snapshot, importWarnings: Self.spaceWidgetWarnings(downgradedCount: downgraded),
            workshopItems: snapshot.workshopItems.sorted { $0.id < $1.id }, displays: displays
        )
    }

    private func displayValidationRules() -> PortableDisplayValidationRules {
        PortableDisplayValidationRules(
            maximumCount: limits.maximumDisplays,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedError,
            invalidEntryError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid display entry.")) },
            invalidResolutionError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid display resolution.")) }
        )
    }

    private func workshopValidationRules() -> PortableWorkshopValidationRules {
        PortableWorkshopValidationRules(
            maximumCount: limits.maximumWorkshopItems,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedError,
            invalidIDError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid or duplicate Workshop ID.")) },
            invalidTitleError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid wallpaper title.")) }
        )
    }

    private static func spaceWidgetWarnings(downgradedCount: Int) -> [String] {
        guard downgradedCount > 0 else { return [] }
        return [
            String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."),
        ]
    }

    func readRegularFile(at url: URL) throws -> Data {
        let rules = PortableFileReadRules(
            maximumBytes: limits.maximumFileBytes,
            unsafeFileError: {
                SyncFolderFailure.unsafeFile(
                    String(localized: "WallpaperMachineSync.json must be a regular file, not a symbolic link or folder.")
                )
            },
            invalidSizeError: {
                SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot is empty or exceeds the 8 MB size limit.")
                )
            }
        )
        return try PortableSetupCodec.readRegularFile(at: url, rules: rules)
    }

    private func parseValidatedRootJSON(from data: Data) throws -> [String: Any] {
        try validateUTF8SnapshotData(data)
        try validateJSONStructure(data, maximumDepth: limits.maximumJSONDepth, maximumNodes: limits.maximumJSONNodes)
        let rootObject = try decodeRootJSONObject(from: data)
        guard Set(rootObject.keys).isSubset(of: Self.allowedTopLevelKeys) else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains unsupported fields and was rejected.")
            )
        }
        let treeLimits = PortableJSONTreeLimits(
            maximumDepth: limits.maximumJSONDepth,
            maximumNodes: limits.maximumJSONNodes,
            oversizedError: oversizedError
        )
        try PortableSetupCodec.validateJSONTree(rootObject, limits: treeLimits)
        return rootObject
    }

    private func validateUTF8SnapshotData(_ data: Data) throws {
        guard !data.isEmpty, data.count <= limits.maximumFileBytes else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot is empty or exceeds the 8 MB size limit.")
            )
        }
        guard let utf8 = String(data: data, encoding: .utf8), !utf8.contains("\0") else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot is not valid UTF-8 text.")
            )
        }
    }

    private func decodeRootJSONObject(from data: Data) throws -> [String: Any] {
        guard let rawJSON = try? JSONSerialization.jsonObject(with: data, options: []),
              let rootObject = rawJSON as? [String: Any]
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This file is not a valid WallpaperMachine sync snapshot.")
            )
        }
        return rootObject
    }

    private func decodeSnapshot(from data: Data) throws -> SyncFolderSnapshot {
        do {
            return try PortableSetupCodec.makeDecoder().decode(SyncFolderSnapshot.self, from: data)
        } catch {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This file is not a supported WallpaperMachine sync snapshot.")
            )
        }
    }

    private func validateSnapshotHeader(_ snapshot: SyncFolderSnapshot) throws {
        guard snapshot.format == SyncFolderSnapshot.formatIdentifier,
              snapshot.schemaVersion == SyncFolderSnapshot.currentSchemaVersion,
              snapshot.exportedAt.timeIntervalSince1970.isFinite
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot version is not supported.")
            )
        }
        guard SetupPackService.isSafeTitle(snapshot.deviceName, limit: limits.maximumNameLength),
              SetupPackService.isSafeTitle(snapshot.appVersion, limit: limits.maximumAppVersionLength)
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid device name or app version.")
            )
        }
    }

    private func validateSnapshotFavorites(_ favorites: [String]) throws {
        guard favorites.count <= limits.maximumFavorites else { throw oversizedError() }
        var seenFavorites = Set<String>()
        for id in favorites {
            guard Self.isSafeWallpaperID(id), seenFavorites.insert(id).inserted else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid favorite wallpaper entry.")
                )
            }
        }
    }

    private func validateSnapshotCollections(_ collections: [WallpaperCollection]) throws {
        guard collections.count <= limits.maximumCollections else { throw oversizedError() }
        var seenCollectionIDs = Set<String>()
        for collection in collections {
            try validateSingleCollection(collection, seenCollectionIDs: &seenCollectionIDs)
        }
    }

    private func validateSingleCollection(
        _ collection: WallpaperCollection,
        seenCollectionIDs: inout Set<String>
    ) throws {
        guard Self.isSafeIdentifier(collection.id),
              seenCollectionIDs.insert(collection.id.lowercased()).inserted,
              Self.validatedRecordName(collection.name) == collection.name,
              collection.wallpaperIDs.count <= limits.maximumCollectionWallpapers
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid collection.")
            )
        }
        try Self.validateCollectionMembers(collection.wallpaperIDs)
    }

    private static func validateCollectionMembers(_ wallpaperIDs: [String]) throws {
        var seenMembers = Set<String>()
        for id in wallpaperIDs {
            guard isSafeWallpaperID(id), seenMembers.insert(id).inserted else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid wallpaper ID in a collection.")
                )
            }
        }
    }

    private func validateSnapshotMetadataAndPlaylists(_ snapshot: SyncFolderSnapshot) throws {
        guard snapshot.metadata.count <= limits.maximumMetadataEntries else { throw oversizedError() }
        for id in snapshot.metadata.keys where !Self.isSafeWallpaperID(id) {
            throw invalidMetadataError()
        }
        try validateSnapshotPlaylistRecords(snapshot.playlists)
    }

    private func validateSnapshotPlaylistRecords(_ playlists: [PlaylistPlan]) throws {
        guard playlists.count <= limits.maximumPlaylists else { throw oversizedError() }
        var seenPlanIDs = Set<String>()
        for plan in playlists {
            guard Self.isSafeIdentifier(plan.id),
                  seenPlanIDs.insert(plan.id.lowercased()).inserted,
                  Self.validatedRecordName(plan.name) == plan.name
            else {
                throw invalidPlaylistError()
            }
        }
    }

    private func validateSnapshotPresets(_ presets: [WallpaperPresetDocument]) throws {
        guard presets.count <= limits.maximumPresets else { throw oversizedError() }
        var seenPresetIDs = Set<String>()
        for presetDoc in presets {
            try Self.validateSingleSnapshotPreset(presetDoc, seenPresetIDs: &seenPresetIDs)
        }
    }

    private static func validateSingleSnapshotPreset(
        _ presetDoc: WallpaperPresetDocument,
        seenPresetIDs: inout Set<String>
    ) throws {
        guard presetDoc.version == WallpaperPresetDocument.currentVersion,
              presetDoc.assets.isEmpty,
              isSafeWallpaperID(presetDoc.preset.wallpaperID),
              seenPresetIDs.insert(presetDoc.preset.id.lowercased()).inserted,
              (try? WallpaperPresetStore.validatePortableStructure(presetDoc.preset)) != nil
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid or non-portable property preset.")
            )
        }
        try validateNoUserShortcutValues(in: presetDoc.preset)
    }

    private func validateSnapshotWidgets(_ widgets: inout [DesktopWidget]) throws -> Int {
        guard widgets.count <= limits.maximumWidgets else { throw oversizedError() }
        var seenWidgetIDs = Set<String>()
        var downgraded = 0
        for index in widgets.indices {
            if try Self.validateSingleSnapshotWidget(&widgets[index], seenWidgetIDs: &seenWidgetIDs) {
                downgraded += 1
            }
        }
        return downgraded
    }

    private static func validateSingleSnapshotWidget(
        _ widget: inout DesktopWidget,
        seenWidgetIDs: inout Set<String>
    ) throws -> Bool {
        guard widget.isValid,
              seenWidgetIDs.insert(widget.id.lowercased()).inserted,
              widget.kind != .image,
              widget.imageAsset == nil
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid or non-portable desktop widget.")
            )
        }
        try validateSnapshotWidgetPlacement(widget.placement)
        return try validateSnapshotWidgetScope(&widget)
    }

    private static func validateSnapshotWidgetPlacement(_ placement: DesktopWidget.Placement) throws {
        guard case .display(let slotID, let name) = placement else { return }
        guard SetupPackService.isSafeDisplaySlotID(slotID),
              !name.contains("\0"),
              !name.contains(where: \.isNewline)
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid display reference in a widget.")
            )
        }
    }

    private static func validateSnapshotWidgetScope(_ widget: inout DesktopWidget) throws -> Bool {
        switch widget.scope {
        case .everywhere:
            return false
        case .wallpapers(let ids):
            guard ids.allSatisfy(isSafeWallpaperID) else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid wallpaper ID in a widget scope.")
                )
            }
            return false
        case .spaces:
            widget.scope = .everywhere
            return true
        }
    }

    private func validateSnapshotLayouts(_ layouts: [WallpaperDisplayLayout]) throws {
        guard layouts.count <= limits.maximumLayouts else { throw oversizedError() }
        var seenLayoutIDs = Set<String>()
        for layout in layouts {
            try validateSingleSnapshotLayout(layout, seenLayoutIDs: &seenLayoutIDs)
        }
    }

    private func validateSingleSnapshotLayout(
        _ layout: WallpaperDisplayLayout,
        seenLayoutIDs: inout Set<String>
    ) throws {
        guard Self.isValidSnapshotLayoutRecord(layout, seenLayoutIDs: &seenLayoutIDs) else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid display layout.")
            )
        }
        for assignment in layout.assignments {
            try validateSnapshotLayoutAssignment(assignment)
        }
    }

    private static func isValidSnapshotLayoutRecord(
        _ layout: WallpaperDisplayLayout,
        seenLayoutIDs: inout Set<String>
    ) -> Bool {
        guard SetupPackService.isSafeDisplaySlotID(layout.id),
              seenLayoutIDs.insert(layout.id.lowercased()).inserted,
              validatedRecordName(layout.name) == layout.name,
              !layout.assignments.isEmpty,
              layout.assignments.count <= 64
        else {
            return false
        }
        return Set(layout.assignments.map(\.displayID)).count == layout.assignments.count
    }

    private func validateSnapshotLayoutAssignment(_ assignment: WallpaperDisplayAssignment) throws {
        guard SetupPackService.isSafeDisplaySlotID(assignment.displayID),
              SetupPackService.isSafeTitle(assignment.displayTitle, limit: limits.maximumTitleLength),
              Self.isSafeWallpaperID(assignment.wallpaperID)
        else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains an invalid wallpaper or display assignment.")
            )
        }
    }

    private func validateSnapshotVideoTrims(_ videoTrims: [String: VideoTrimRange]) throws {
        guard videoTrims.count <= limits.maximumVideoTrims else { throw oversizedError() }
        for (wallpaperID, range) in videoTrims {
            guard Self.isSafeWallpaperID(wallpaperID),
                  (try? VideoTrimRange(startSeconds: range.startSeconds, endSeconds: range.endSeconds)) != nil
            else {
                throw invalidTrimError()
            }
        }
    }

    static func validateNoUserShortcutValues(in preset: WallpaperPropertyPreset) throws {
        for property in preset.properties {
            if case .string(let raw) = property.value, PortableSetupCodec.isUserShortcutBindingValue(raw) {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid or non-portable property preset.")
                )
            }
        }
    }

    // MARK: - Pre-Decoder Raw JSON & Linear Byte Structure Guards

    private func validateRawMetadata(_ raw: Any?) throws {
        guard let raw else { return }
        guard let records = raw as? [String: Any] else { throw invalidMetadataError() }
        guard records.count <= limits.maximumMetadataEntries else { throw oversizedError() }
        for (wallpaperID, record) in records {
            guard Self.isSafeWallpaperID(wallpaperID),
                  WallpaperMetadata.rawSchema.accepts(record)
            else {
                throw invalidMetadataError()
            }
        }
    }

    private func validateRawPlaylists(_ raw: Any?) throws {
        guard let raw else { return }
        guard let records = raw as? [[String: Any]] else { throw invalidPlaylistError() }
        guard records.count <= limits.maximumPlaylists else { throw oversizedError() }
        let schema = DisplayPlaylist.rawSchema(DisplayPlaylist.RawIdentifiers(
            wallpaper: { Self.isSafeWallpaperID($0) },
            record: { Self.isSafeIdentifier($0) },
            maximumWallpapers: limits.maximumCollectionWallpapers
        ))
        for plan in records {
            try validateRawPlaylistPlan(plan, schema: schema)
        }
    }

    private func validateRawPlaylistPlan(_ plan: [String: Any], schema: RawJSONSchema) throws {
        let allowedPlanKeys: Set<String> = ["id", "name", "playlist"]
        guard Set(plan.keys).isSubset(of: allowedPlanKeys),
              let playlist = plan["playlist"] as? [String: Any]
        else {
            throw invalidPlaylistError()
        }
        if let path = schema.rejectedPath(in: playlist) {
            throw playlistError(at: path, in: playlist)
        }
    }

    private func playlistError(at path: [String], in playlist: [String: Any]) -> SyncFolderFailure {
        guard path.count == 2,
              path[0] == "smartQuery",
              (path[1] == "requiredTags" || path[1] == "excludedTags"),
              let query = playlist["smartQuery"] as? [String: Any],
              query[path[1]] is [String]
        else {
            return invalidPlaylistError()
        }
        return invalidMetadataError()
    }

    private func validateRawVideoTrims(_ raw: Any?) throws {
        guard let raw else { return }
        guard let records = raw as? [String: Any] else { throw invalidTrimError() }
        guard records.count <= limits.maximumVideoTrims else { throw oversizedError() }
        for (wallpaperID, value) in records {
            try validateSingleRawVideoTrim(wallpaperID: wallpaperID, value: value)
        }
    }

    private func validateSingleRawVideoTrim(wallpaperID: String, value: Any) throws {
        let allowed: Set<String> = ["startSeconds", "endSeconds"]
        guard Self.isSafeWallpaperID(wallpaperID),
              let entry = value as? [String: Any],
              Set(entry.keys) == allowed,
              let start = StrictJSONValue.number(entry["startSeconds"]),
              let end = StrictJSONValue.number(entry["endSeconds"]),
              (try? VideoTrimRange(startSeconds: start, endSeconds: end)) != nil
        else {
            throw invalidTrimError()
        }
    }

    private func validateJSONStructure(_ data: Data, maximumDepth: Int, maximumNodes: Int) throws {
        var scanner = LinearJSONStructureScanner(
            maximumDepth: maximumDepth,
            maximumNodes: maximumNodes,
            oversizedError: oversizedError,
            malformedError: {
                SyncFolderFailure.invalidSnapshot(
                    String(localized: "This file is not a valid WallpaperMachine sync snapshot.")
                )
            }
        )
        try scanner.scan(data)
    }

    private func oversizedError() -> SyncFolderFailure {
        .invalidSnapshot(String(localized: "This sync snapshot exceeds the supported depth or item limits."))
    }

    private func invalidMetadataError() -> SyncFolderFailure {
        .invalidSnapshot(String(localized: "This sync snapshot contains an invalid wallpaper metadata entry."))
    }

    private func invalidPlaylistError() -> SyncFolderFailure {
        .invalidSnapshot(String(localized: "This sync snapshot contains an invalid saved playlist."))
    }

    private func invalidTrimError() -> SyncFolderFailure {
        .invalidSnapshot(String(localized: "This sync snapshot contains an invalid video trim range."))
    }
}

/// Streaming O(n) / O(1)-space UTF-8 JSON depth and value-node counter.
private struct LinearJSONStructureScanner {
    private let maximumDepth: Int
    private let maximumNodes: Int
    private let oversizedError: () -> SyncFolderFailure
    private let malformedError: () -> SyncFolderFailure

    private var depth = 0
    private var nodes = 0
    private var inString = false
    private var escaped = false
    private var inPrimitive = false
    private var justClosedString = false

    init(
        maximumDepth: Int,
        maximumNodes: Int,
        oversizedError: @escaping () -> SyncFolderFailure,
        malformedError: @escaping () -> SyncFolderFailure
    ) {
        self.maximumDepth = maximumDepth
        self.maximumNodes = maximumNodes
        self.oversizedError = oversizedError
        self.malformedError = malformedError
    }

    mutating func scan(_ data: Data) throws {
        for byte in data {
            try step(byte)
        }
        if justClosedString {
            try incrementNode()
        }
        guard depth == 0, !inString else {
            throw malformedError()
        }
    }

    private mutating func step(_ byte: UInt8) throws {
        if inString {
            stepInString(byte)
            return
        }
        if try consumePostStringByte(byte) {
            return
        }
        try stepToken(byte)
    }

    private mutating func stepInString(_ byte: UInt8) {
        if escaped {
            escaped = false
        } else if byte == 0x5C {
            escaped = true
        } else if byte == 0x22 {
            inString = false
            justClosedString = true
        }
    }

    private mutating func consumePostStringByte(_ byte: UInt8) throws -> Bool {
        guard justClosedString else { return false }
        switch byte {
        case 0x20, 0x09, 0x0A, 0x0D:
            return true
        case 0x3A:
            justClosedString = false
            inPrimitive = false
            return true
        default:
            try incrementNode()
            justClosedString = false
            return false
        }
    }

    private mutating func stepToken(_ byte: UInt8) throws {
        switch byte {
        case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x3A:
            inPrimitive = false
        case 0x22:
            inPrimitive = false
            inString = true
        case 0x7B, 0x5B:
            try openContainer()
        case 0x7D, 0x5D:
            try closeContainer()
        default:
            try stepPrimitive()
        }
    }

    private mutating func openContainer() throws {
        inPrimitive = false
        depth += 1
        if depth > maximumDepth { throw oversizedError() }
        try incrementNode()
    }

    private mutating func closeContainer() throws {
        inPrimitive = false
        depth -= 1
        if depth < 0 { throw malformedError() }
    }

    private mutating func stepPrimitive() throws {
        guard !inPrimitive else { return }
        inPrimitive = true
        try incrementNode()
    }

    private mutating func incrementNode() throws {
        nodes += 1
        if nodes > maximumNodes { throw oversizedError() }
    }
}
