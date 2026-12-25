import Foundation

extension SyncFolderService {
    /// Builds a clean, portable `SyncFolderSnapshot` from `state`, encodes it to deterministic UTF-8
    /// JSON, and self-validates the encoded bytes through `parseAndValidate(data:)`.
    func buildSnapshot(
        from state: SyncFolderLocalState
    ) throws -> (snapshot: SyncFolderSnapshot, data: Data, sanitization: SyncFolderSanitizationSummary, notes: [String]) {
        var sanitization = SyncFolderSanitizationSummary()
        var workshopIDs = Set<String>()
        let collect: (String) -> Void = { id in
            if let valid = SetupPackService.validatedWorkshopID(id) { workshopIDs.insert(valid) }
        }
        state.installedWallpaperIDs.forEach(collect)
        state.libraryTitles.keys.forEach(collect)
        let favorites = state.favorites.filter(Self.isSafeWallpaperID).sorted()
        favorites.forEach(collect)

        let collections = Self.sanitizeCollections(state.collections, sanitization: &sanitization, collectWorkshopID: collect)
        let metadata = Self.sanitizeMetadata(state.metadata, sanitization: &sanitization, collectWorkshopID: collect)
        let playlists = Self.sanitizePlaylists(state.playlists, sanitization: &sanitization, collectWorkshopID: collect)
        let presets = Self.sanitizePresets(state.presets, sanitization: &sanitization, collectWorkshopID: collect)
        var slots = PortableDisplaySlotAllocator(targets: state.displays, maximumTitleLength: limits.maximumTitleLength)
        var widgets = Self.sanitizeWidgets(state.widgets, slots: &slots, sanitization: &sanitization, collectWorkshopID: collect)
        var layouts = Self.sanitizeLayouts(state.layouts, slots: &slots, sanitization: &sanitization, collectWorkshopID: collect)
        let descriptors = slots.canonicalizePrimaryFirst(widgets: &widgets, layouts: &layouts)
        let trims = Self.sanitizeVideoTrims(state.videoTrims, sanitization: &sanitization, collectWorkshopID: collect)
        let items = buildSnapshotWorkshopItems(from: workshopIDs, libraryTitles: state.libraryTitles)

        let snapshot = SyncFolderSnapshot(
            exportedAt: state.now,
            deviceName: Self.sanitizedSingleLine(state.deviceName, limit: limits.maximumNameLength, fallback: "Mac"),
            appVersion: Self.sanitizedSingleLine(state.appVersion, limit: limits.maximumAppVersionLength, fallback: "0.0.0"),
            displays: descriptors, workshopItems: items, favorites: favorites, collections: collections,
            metadata: metadata, playlists: playlists, presets: presets, widgets: widgets,
            layouts: layouts, videoTrims: trims,
            sanitization: sanitization.hasAdjustments ? sanitization : nil
        )
        let data = try PortableSetupCodec.makeEncoder().encode(snapshot)
        _ = try parseAndValidate(data: data)
        return (snapshot, data, sanitization, Self.sanitizationNotes(for: sanitization))
    }

    private func buildSnapshotWorkshopItems(
        from workshopIDs: Set<String>,
        libraryTitles: [String: String]
    ) -> [SetupPackWorkshopItem] {
        workshopIDs.sorted().map { id in
            let title = libraryTitles[id].flatMap { raw -> String? in
                let cleaned = Self.sanitizedSingleLine(raw, limit: limits.maximumTitleLength, fallback: "")
                return cleaned.isEmpty ? nil : cleaned
            }
            return SetupPackWorkshopItem(id: id, title: title)
        }
    }

    private static func sanitizeCollections(
        _ collections: [WallpaperCollection],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [WallpaperCollection] {
        var sanitized: [WallpaperCollection] = []
        var seenIDs = Set<String>()
        for collection in collections {
            guard isSafeIdentifier(collection.id),
                  seenIDs.insert(collection.id.lowercased()).inserted,
                  let validName = validatedRecordName(collection.name)
            else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            var seenMembers = Set<String>()
            let members = collection.wallpaperIDs.filter {
                isSafeWallpaperID($0) && seenMembers.insert($0).inserted
            }
            members.forEach(collectWorkshopID)
            sanitized.append(WallpaperCollection(id: collection.id, name: validName, wallpaperIDs: members))
        }
        return sanitized
    }

    private static func sanitizeMetadata(
        _ metadata: [String: WallpaperMetadata],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [String: WallpaperMetadata] {
        var sanitized: [String: WallpaperMetadata] = [:]
        for (wallpaperID, rawMeta) in metadata {
            guard isSafeWallpaperID(wallpaperID) else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            let normalized = WallpaperMetadata(
                customTags: rawMeta.customTags,
                rating: rawMeta.rating,
                note: rawMeta.note,
                excludedFromRotation: rawMeta.excludedFromRotation
            )
            guard !normalized.isEmpty else { continue }
            sanitized[wallpaperID] = normalized
            collectWorkshopID(wallpaperID)
        }
        return sanitized
    }

    private static func sanitizePlaylists(
        _ playlists: [PlaylistPlan],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [PlaylistPlan] {
        var sanitized: [PlaylistPlan] = []
        var seenPlanIDs = Set<String>()
        for plan in playlists {
            guard isSafeIdentifier(plan.id),
                  seenPlanIDs.insert(plan.id.lowercased()).inserted,
                  let validName = validatedRecordName(plan.name)
            else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            let playlist = sanitizePlaylistPayload(plan.playlist, collectWorkshopID: collectWorkshopID)
            sanitized.append(PlaylistPlan(id: plan.id, name: validName, playlist: playlist))
        }
        return sanitized
    }

    private static func sanitizePlaylistPayload(
        _ raw: DisplayPlaylist,
        collectWorkshopID: (String) -> Void
    ) -> DisplayPlaylist {
        var playlist = raw
        playlist.planID = nil
        var seenList = Set<String>()
        playlist.wallpaperIDs = playlist.wallpaperIDs.filter {
            isSafeWallpaperID($0) && seenList.insert($0).inserted
        }
        if let day = playlist.dayWallpaperID, !isSafeWallpaperID(day) { playlist.dayWallpaperID = nil }
        if let night = playlist.nightWallpaperID, !isSafeWallpaperID(night) { playlist.nightWallpaperID = nil }
        if let cid = playlist.collectionID, !isSafeIdentifier(cid) { playlist.collectionID = nil }
        if let query = playlist.smartQuery {
            playlist.smartQuery = SmartPlaylistQuery(
                requiredTags: query.requiredTags,
                excludedTags: query.excludedTags,
                types: query.types,
                minimumRating: query.minimumRating,
                maximumEnergy: query.maximumEnergy,
                favoritesOnly: query.favoritesOnly,
                excludeMature: query.excludeMature
            )
        }
        playlist.wallpaperIDs.forEach(collectWorkshopID)
        if let day = playlist.dayWallpaperID { collectWorkshopID(day) }
        if let night = playlist.nightWallpaperID { collectWorkshopID(night) }
        return playlist
    }

    private static func sanitizePresets(
        _ presets: [WallpaperPropertyPreset],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [WallpaperPresetDocument] {
        var sanitized: [WallpaperPresetDocument] = []
        var seenPresetIDs = Set<String>()
        for preset in presets {
            guard isSafeWallpaperID(preset.wallpaperID),
                  seenPresetIDs.insert(preset.id.lowercased()).inserted
            else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            var copy = preset
            for index in copy.properties.indices {
                var property = copy.properties[index]
                let outcome = PortableSetupCodec.sanitizePresetProperty(
                    &property, stripUserShortcuts: true
                )
                if outcome.strippedPath { sanitization.strippedPresetPaths += 1 }
                if outcome.strippedShortcut { sanitization.strippedUserShortcutBindings += 1 }
                copy.properties[index] = property
            }
            do {
                try WallpaperPresetStore.validatePortableStructure(copy)
                try validateNoUserShortcutValues(in: copy)
                collectWorkshopID(copy.wallpaperID)
                sanitized.append(WallpaperPresetDocument(preset: copy, assets: [:]))
            } catch {
                sanitization.omittedUnsafeItems += 1
            }
        }
        return sanitized
    }

    private static func sanitizeWidgets(
        _ widgets: [DesktopWidget],
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [DesktopWidget] {
        var sanitized: [DesktopWidget] = []
        var seenWidgetIDs = Set<String>()
        for widget in widgets {
            if widget.kind == .image || widget.imageAsset != nil {
                sanitization.omittedImageWidgets += 1
                continue
            }
            guard seenWidgetIDs.insert(widget.id.lowercased()).inserted else { continue }
            var copy = widget.clamped()
            copy.imageAsset = nil
            switch copy.scope {
            case .everywhere:
                break
            case .spaces:
                copy.scope = .everywhere
                sanitization.downgradedSpaceWidgets += 1
            case .wallpapers(let ids):
                let portableIDs = ids.filter(isSafeWallpaperID)
                if portableIDs.isEmpty {
                    copy.scope = .everywhere
                } else {
                    copy.scope = .wallpapers(portableIDs)
                    portableIDs.forEach(collectWorkshopID)
                }
            }
            if case .display(let uuid, let name) = copy.placement {
                let slot = slots.register(sourceKey: uuid, fallbackName: name)
                copy.placement = .display(uuid: slot.slotID, name: slot.name)
            }
            guard copy.isValid else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            sanitized.append(copy)
        }
        return sanitized
    }

    private static func sanitizeLayouts(
        _ layouts: [WallpaperDisplayLayout],
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [WallpaperDisplayLayout] {
        var sanitized: [WallpaperDisplayLayout] = []
        var seenLayoutIDs = Set<String>()
        for layout in layouts {
            guard isSafeIdentifier(layout.id),
                  seenLayoutIDs.insert(layout.id.lowercased()).inserted,
                  let validName = validatedRecordName(layout.name)
            else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            var portableAssignments: [WallpaperDisplayAssignment] = []
            var seenSlots = Set<String>()
            for assignment in layout.assignments {
                guard isSafeWallpaperID(assignment.wallpaperID) else {
                    sanitization.omittedUnsafeItems += 1
                    continue
                }
                let slot = slots.register(
                    sourceKey: assignment.displayID, fallbackName: assignment.displayTitle
                )
                guard seenSlots.insert(slot.slotID).inserted else { continue }
                collectWorkshopID(assignment.wallpaperID)
                portableAssignments.append(
                    WallpaperDisplayAssignment(
                        displayID: slot.slotID,
                        displayTitle: slot.name,
                        wallpaperID: assignment.wallpaperID
                    )
                )
            }
            guard !portableAssignments.isEmpty else { continue }
            sanitized.append(
                WallpaperDisplayLayout(
                    id: layout.id,
                    name: validName,
                    assignments: portableAssignments,
                    autoApplyOnConnect: false
                )
            )
        }
        return sanitized
    }

    private static func sanitizeVideoTrims(
        _ videoTrims: [String: VideoTrimRange],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [String: VideoTrimRange] {
        var sanitized: [String: VideoTrimRange] = [:]
        for (wallpaperID, range) in videoTrims {
            guard isSafeWallpaperID(wallpaperID),
                  let validated = try? VideoTrimRange(
                      startSeconds: range.startSeconds,
                      endSeconds: range.endSeconds
                  )
            else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            sanitized[wallpaperID] = validated
            collectWorkshopID(wallpaperID)
        }
        return sanitized
    }

    static func sanitizationNotes(for summary: SyncFolderSanitizationSummary) -> [String] {
        var notes: [String] = []
        if summary.downgradedSpaceWidgets > 0 {
            notes.append(
                String(
                    localized:
                        "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."
                )
            )
        }
        if summary.omittedImageWidgets > 0 {
            notes.append(
                String(
                    localized:
                        "Static image sticker widgets were omitted because sync snapshots do not copy media files."
                )
            )
        }
        if summary.strippedPresetPaths > 0 {
            notes.append(
                String(
                    localized:
                        "Local file paths in property presets were cleared so private paths are not synced."
                )
            )
        }
        if summary.strippedUserShortcutBindings > 0 {
            notes.append(
                String(
                    localized:
                        "Custom app and Apple Shortcut bindings in presets were cleared so they stay local to each Mac."
                )
            )
        }
        return notes
    }
}
