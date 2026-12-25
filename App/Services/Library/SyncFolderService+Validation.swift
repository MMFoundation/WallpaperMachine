import Foundation

extension SyncFolderService {
    /// Parses and strictly validates raw `WallpaperMachineSync.json` bytes with
    /// `WallpaperBackupService`-grade hygiene.
    func parseAndValidate(data: Data) throws -> (snapshot: SyncFolderSnapshot, importWarnings: [String]) {
        let rootObject = try parseValidatedRootJSON(from: data)
        try validateRawMetadata(rootObject["metadata"])
        try validateRawPlaylists(rootObject["playlists"])
        try validateRawVideoTrims(rootObject["videoTrims"])

        var snapshot = try decodeSnapshot(from: data)
        try validateSnapshotHeader(snapshot)
        try PortableSetupCodec.validateDisplayDescriptors(
            snapshot.displays,
            maximumCount: limits.maximumDisplays,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedError,
            invalidEntryError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid display entry.")) },
            invalidResolutionError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid display resolution.")) }
        )
        try PortableSetupCodec.validateWorkshopItems(
            snapshot.workshopItems,
            maximumCount: limits.maximumWorkshopItems,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedError,
            invalidIDError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid or duplicate Workshop ID.")) },
            invalidTitleError: { SyncFolderFailure.invalidSnapshot(String(localized: "This sync snapshot contains an invalid wallpaper title.")) }
        )
        try validateSnapshotFavoritesAndCollections(snapshot)
        try validateSnapshotMetadataAndPlaylists(snapshot)
        try validateSnapshotPresets(snapshot.presets)
        let downgradedIncomingSpaceWidgets = try validateSnapshotWidgets(&snapshot.widgets)
        try validateSnapshotLayouts(snapshot.layouts)
        try validateSnapshotVideoTrims(snapshot.videoTrims)

        var importWarnings: [String] = []
        if downgradedIncomingSpaceWidgets > 0 {
            importWarnings.append(
                String(
                    localized:
                        "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."
                )
            )
        }
        return (snapshot, importWarnings)
    }

    func readRegularFile(at url: URL) throws -> Data {
        try PortableSetupCodec.readRegularFile(
            at: url,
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
    }

    private func parseValidatedRootJSON(from data: Data) throws -> [String: Any] {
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
        try validateJSONStructure(
            data,
            maximumDepth: limits.maximumJSONDepth,
            maximumNodes: limits.maximumJSONNodes
        )

        let rawJSON: Any
        do {
            rawJSON = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This file is not a valid WallpaperMachine sync snapshot.")
            )
        }
        guard let rootObject = rawJSON as? [String: Any] else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This file is not a valid WallpaperMachine sync snapshot.")
            )
        }
        guard Set(rootObject.keys).isSubset(of: Self.allowedTopLevelKeys) else {
            throw SyncFolderFailure.invalidSnapshot(
                String(localized: "This sync snapshot contains unsupported fields and was rejected.")
            )
        }
        var visitedNodes = 0
        try PortableSetupCodec.validateJSONTree(
            rootObject,
            maximumDepth: limits.maximumJSONDepth,
            maximumNodes: limits.maximumJSONNodes,
            visited: &visitedNodes,
            oversizedError: oversizedError
        )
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

    private func validateSnapshotFavoritesAndCollections(_ snapshot: SyncFolderSnapshot) throws {
        guard snapshot.favorites.count <= limits.maximumFavorites else { throw oversizedError() }
        var seenFavorites = Set<String>()
        for id in snapshot.favorites {
            guard Self.isSafeWallpaperID(id), seenFavorites.insert(id).inserted else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid favorite wallpaper entry.")
                )
            }
        }

        guard snapshot.collections.count <= limits.maximumCollections else { throw oversizedError() }
        var seenCollectionIDs = Set<String>()
        for collection in snapshot.collections {
            guard Self.isSafeIdentifier(collection.id),
                  seenCollectionIDs.insert(collection.id.lowercased()).inserted,
                  let validName = Self.validatedRecordName(collection.name),
                  validName == collection.name,
                  collection.wallpaperIDs.count <= limits.maximumCollectionWallpapers
            else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid collection.")
                )
            }
            var seenMembers = Set<String>()
            for id in collection.wallpaperIDs {
                guard Self.isSafeWallpaperID(id), seenMembers.insert(id).inserted else {
                    throw SyncFolderFailure.invalidSnapshot(
                        String(localized: "This sync snapshot contains an invalid wallpaper ID in a collection.")
                    )
                }
            }
        }
    }

    private func validateSnapshotMetadataAndPlaylists(_ snapshot: SyncFolderSnapshot) throws {
        guard snapshot.metadata.count <= limits.maximumMetadataEntries else { throw oversizedError() }
        for id in snapshot.metadata.keys where !Self.isSafeWallpaperID(id) {
            throw invalidMetadataError()
        }

        guard snapshot.playlists.count <= limits.maximumPlaylists else { throw oversizedError() }
        var seenPlanIDs = Set<String>()
        for plan in snapshot.playlists {
            guard Self.isSafeIdentifier(plan.id),
                  seenPlanIDs.insert(plan.id.lowercased()).inserted,
                  let validName = Self.validatedRecordName(plan.name),
                  validName == plan.name
            else {
                throw invalidPlaylistError()
            }
        }
    }

    private func validateSnapshotPresets(_ presets: [WallpaperPresetDocument]) throws {
        guard presets.count <= limits.maximumPresets else { throw oversizedError() }
        var seenPresetIDs = Set<String>()
        for presetDoc in presets {
            guard presetDoc.version == WallpaperPresetDocument.currentVersion,
                  presetDoc.assets.isEmpty,
                  Self.isSafeWallpaperID(presetDoc.preset.wallpaperID),
                  seenPresetIDs.insert(presetDoc.preset.id.lowercased()).inserted
            else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid or non-portable property preset.")
                )
            }
            do {
                try WallpaperPresetStore.validatePortableStructure(presetDoc.preset)
                try Self.validateNoUserShortcutValues(in: presetDoc.preset)
            } catch {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid or non-portable property preset.")
                )
            }
        }
    }

    private func validateSnapshotWidgets(_ widgets: inout [DesktopWidget]) throws -> Int {
        guard widgets.count <= limits.maximumWidgets else { throw oversizedError() }
        var seenWidgetIDs = Set<String>()
        var downgradedIncomingSpaceWidgets = 0
        for index in widgets.indices {
            var widget = widgets[index]
            guard widget.isValid,
                  seenWidgetIDs.insert(widget.id.lowercased()).inserted,
                  widget.kind != .image,
                  widget.imageAsset == nil
            else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid or non-portable desktop widget.")
                )
            }
            if case .display(let slotID, let name) = widget.placement {
                guard SetupPackService.isSafeDisplaySlotID(slotID),
                      !name.contains("\0"), !name.contains(where: \.isNewline)
                else {
                    throw SyncFolderFailure.invalidSnapshot(
                        String(localized: "This sync snapshot contains an invalid display reference in a widget.")
                    )
                }
            }
            switch widget.scope {
            case .everywhere:
                break
            case .wallpapers(let ids):
                guard ids.allSatisfy(Self.isSafeWallpaperID) else {
                    throw SyncFolderFailure.invalidSnapshot(
                        String(localized: "This sync snapshot contains an invalid wallpaper ID in a widget scope.")
                    )
                }
            case .spaces:
                widget.scope = .everywhere
                widgets[index] = widget
                downgradedIncomingSpaceWidgets += 1
            }
        }
        return downgradedIncomingSpaceWidgets
    }

    private func validateSnapshotLayouts(_ layouts: [WallpaperDisplayLayout]) throws {
        guard layouts.count <= limits.maximumLayouts else { throw oversizedError() }
        var seenLayoutIDs = Set<String>()
        for layout in layouts {
            guard SetupPackService.isSafeDisplaySlotID(layout.id),
                  seenLayoutIDs.insert(layout.id.lowercased()).inserted,
                  let validName = Self.validatedRecordName(layout.name),
                  validName == layout.name,
                  !layout.assignments.isEmpty,
                  layout.assignments.count <= 64,
                  Set(layout.assignments.map(\.displayID)).count == layout.assignments.count
            else {
                throw SyncFolderFailure.invalidSnapshot(
                    String(localized: "This sync snapshot contains an invalid display layout.")
                )
            }
            for assignment in layout.assignments {
                guard SetupPackService.isSafeDisplaySlotID(assignment.displayID),
                      SetupPackService.isSafeTitle(assignment.displayTitle, limit: limits.maximumTitleLength),
                      Self.isSafeWallpaperID(assignment.wallpaperID)
                else {
                    throw SyncFolderFailure.invalidSnapshot(
                        String(localized: "This sync snapshot contains an invalid wallpaper or display assignment.")
                    )
                }
            }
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
            if case .string(let raw) = property.value, Self.isUserShortcutBindingValue(raw) {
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
            guard Self.isSafeWallpaperID(wallpaperID), WallpaperMetadata.rawSchema.accepts(record) else {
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
        let allowedPlanKeys: Set<String> = ["id", "name", "playlist"]
        for plan in records {
            guard Set(plan.keys).isSubset(of: allowedPlanKeys),
                  let playlist = plan["playlist"] as? [String: Any]
            else {
                throw invalidPlaylistError()
            }
            if let path = schema.rejectedPath(in: playlist) {
                throw playlistError(at: path, in: playlist)
            }
        }
    }

    private func playlistError(at path: [String], in playlist: [String: Any]) -> SyncFolderFailure {
        guard path.count == 2, path[0] == "smartQuery",
              path[1] == "requiredTags" || path[1] == "excludedTags",
              let query = playlist["smartQuery"] as? [String: Any], query[path[1]] is [String]
        else { return invalidPlaylistError() }
        return invalidMetadataError()
    }

    private func validateRawVideoTrims(_ raw: Any?) throws {
        guard let raw else { return }
        guard let records = raw as? [String: Any] else { throw invalidTrimError() }
        guard records.count <= limits.maximumVideoTrims else { throw oversizedError() }
        let allowed: Set<String> = ["startSeconds", "endSeconds"]
        for (wallpaperID, value) in records {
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
    }

    /// Scans raw UTF-8 JSON bytes in O(n) time and O(1) stack space to reject excessive nesting,
    /// unbounded value node counts, or unbalanced/unterminated structure before `JSONSerialization`
    /// allocates any memory.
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
    let maximumDepth: Int
    let maximumNodes: Int
    let oversizedError: () -> SyncFolderFailure
    let malformedError: () -> SyncFolderFailure

    private var depth = 0
    private var nodes = 0
    private var inString = false
    private var escaped = false
    private var inPrimitive = false
    private var justClosedString = false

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
            if escaped {
                escaped = false
            } else if byte == 0x5C {
                escaped = true
            } else if byte == 0x22 {
                inString = false
                justClosedString = true
            }
            return
        }
        if justClosedString {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                return
            case 0x3A:
                justClosedString = false
                inPrimitive = false
                return
            default:
                try incrementNode()
                justClosedString = false
            }
        }
        try stepToken(byte)
    }

    private mutating func stepToken(_ byte: UInt8) throws {
        switch byte {
        case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x3A:
            inPrimitive = false
        case 0x22:
            inPrimitive = false
            inString = true
        case 0x7B, 0x5B:
            inPrimitive = false
            depth += 1
            if depth > maximumDepth { throw oversizedError() }
            try incrementNode()
        case 0x7D, 0x5D:
            inPrimitive = false
            depth -= 1
            if depth < 0 { throw malformedError() }
        default:
            if !inPrimitive {
                inPrimitive = true
                try incrementNode()
            }
        }
    }

    private mutating func incrementNode() throws {
        nodes += 1
        if nodes > maximumNodes { throw oversizedError() }
    }
}
