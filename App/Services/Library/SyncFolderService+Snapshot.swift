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
            SetupPackWorkshopItem(id: id, title: sanitizedWorkshopTitle(for: id, in: libraryTitles))
        }
    }

    private func sanitizedWorkshopTitle(for id: String, in libraryTitles: [String: String]) -> String? {
        guard let raw = libraryTitles[id] else { return nil }
        let cleaned = Self.sanitizedSingleLine(raw, limit: limits.maximumTitleLength, fallback: "")
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func sanitizeCollections(
        _ collections: [WallpaperCollection],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [WallpaperCollection] {
        var sanitized: [WallpaperCollection] = []
        var seenIDs = Set<String>()
        for collection in collections {
            guard let clean = sanitizeSingleCollection(collection, seenIDs: &seenIDs, collectWorkshopID: collectWorkshopID) else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            sanitized.append(clean)
        }
        return sanitized
    }

    private static func sanitizeSingleCollection(
        _ collection: WallpaperCollection,
        seenIDs: inout Set<String>,
        collectWorkshopID: (String) -> Void
    ) -> WallpaperCollection? {
        guard isSafeIdentifier(collection.id),
              seenIDs.insert(collection.id.lowercased()).inserted,
              let validName = validatedRecordName(collection.name)
        else {
            return nil
        }
        let members = deduplicatedSafeWallpaperIDs(collection.wallpaperIDs)
        members.forEach(collectWorkshopID)
        return WallpaperCollection(id: collection.id, name: validName, wallpaperIDs: members)
    }

    private static func deduplicatedSafeWallpaperIDs(_ rawIDs: [String]) -> [String] {
        var seen = Set<String>()
        return rawIDs.filter { id in
            guard isSafeWallpaperID(id) else { return false }
            return seen.insert(id).inserted
        }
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
            if !normalized.isEmpty {
                sanitized[wallpaperID] = normalized
                collectWorkshopID(wallpaperID)
            }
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
        playlist.wallpaperIDs = deduplicatedSafeWallpaperIDs(playlist.wallpaperIDs)
        playlist.dayWallpaperID = safeOptionalWallpaperID(playlist.dayWallpaperID)
        playlist.nightWallpaperID = safeOptionalWallpaperID(playlist.nightWallpaperID)
        if let cid = playlist.collectionID, !isSafeIdentifier(cid) { playlist.collectionID = nil }
        playlist.smartQuery = normalizedSmartQuery(playlist.smartQuery)
        recordPlaylistWorkshopIDs(playlist, collectWorkshopID: collectWorkshopID)
        return playlist
    }

    private static func safeOptionalWallpaperID(_ candidate: String?) -> String? {
        guard let candidate, isSafeWallpaperID(candidate) else { return nil }
        return candidate
    }

    private static func normalizedSmartQuery(_ query: SmartPlaylistQuery?) -> SmartPlaylistQuery? {
        guard let query else { return nil }
        return SmartPlaylistQuery(
            requiredTags: query.requiredTags,
            excludedTags: query.excludedTags,
            types: query.types,
            minimumRating: query.minimumRating,
            maximumEnergy: query.maximumEnergy,
            favoritesOnly: query.favoritesOnly,
            excludeMature: query.excludeMature
        )
    }

    private static func recordPlaylistWorkshopIDs(
        _ playlist: DisplayPlaylist,
        collectWorkshopID: (String) -> Void
    ) {
        playlist.wallpaperIDs.forEach(collectWorkshopID)
        if let day = playlist.dayWallpaperID { collectWorkshopID(day) }
        if let night = playlist.nightWallpaperID { collectWorkshopID(night) }
    }

    private static func sanitizePresets(
        _ presets: [WallpaperPropertyPreset],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [WallpaperPropertyPresetDocument] {
        var sanitized: [WallpaperPresetDocument] = []
        var seenPresetIDs = Set<String>()
        for preset in presets {
            if let doc = sanitizeSinglePreset(preset, seenIDs: &seenPresetIDs, sanitization: &sanitization) {
                collectWorkshopID(doc.preset.wallpaperID)
                sanitized.append(doc)
            }
        }
        return sanitized
    }

    private typealias WallpaperPropertyPresetDocument = WallpaperPresetDocument

    private static func sanitizeSinglePreset(
        _ preset: WallpaperPropertyPreset,
        seenIDs: inout Set<String>,
        sanitization: inout SyncFolderSanitizationSummary
    ) -> WallpaperPresetDocument? {
        guard isSafeWallpaperID(preset.wallpaperID),
              seenIDs.insert(preset.id.lowercased()).inserted
        else {
            sanitization.omittedUnsafeItems += 1
            return nil
        }
        var copy = preset
        sanitizePresetProperties(&copy.properties, sanitization: &sanitization)
        guard isPortablePresetValid(copy) else {
            sanitization.omittedUnsafeItems += 1
            return nil
        }
        return WallpaperPresetDocument(preset: copy, assets: [:])
    }

    private static func sanitizePresetProperties(
        _ properties: inout [WallpaperPresetProperty],
        sanitization: inout SyncFolderSanitizationSummary
    ) {
        for index in properties.indices {
            var property = properties[index]
            let outcome = PortableSetupCodec.sanitizePresetProperty(&property, stripUserShortcuts: true)
            if outcome.strippedPath { sanitization.strippedPresetPaths += 1 }
            if outcome.strippedShortcut { sanitization.strippedUserShortcutBindings += 1 }
            properties[index] = property
        }
    }

    private static func isPortablePresetValid(_ preset: WallpaperPropertyPreset) -> Bool {
        guard (try? WallpaperPresetStore.validatePortableStructure(preset)) != nil else { return false }
        return (try? validateNoUserShortcutValues(in: preset)) != nil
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
            if isImageWidget(widget) {
                sanitization.omittedImageWidgets += 1
                continue
            }
            guard seenWidgetIDs.insert(widget.id.lowercased()).inserted else { continue }
            if let clean = sanitizePortableWidget(widget, slots: &slots, sanitization: &sanitization, collectWorkshopID: collectWorkshopID) {
                sanitized.append(clean)
            }
        }
        return sanitized
    }

    private static func isImageWidget(_ widget: DesktopWidget) -> Bool {
        widget.kind == .image || widget.imageAsset != nil
    }

    private static func sanitizePortableWidget(
        _ widget: DesktopWidget,
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> DesktopWidget? {
        var copy = widget.clamped()
        copy.imageAsset = nil
        copy.scope = sanitizeWidgetScope(copy.scope, sanitization: &sanitization, collectWorkshopID: collectWorkshopID)
        if case .display(let uuid, let name) = copy.placement {
            let slot = slots.register(sourceKey: uuid, fallbackName: name)
            copy.placement = .display(uuid: slot.slotID, name: slot.name)
        }
        guard copy.isValid else {
            sanitization.omittedUnsafeItems += 1
            return nil
        }
        return copy
    }

    private static func sanitizeWidgetScope(
        _ scope: DesktopWidget.Scope,
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> DesktopWidget.Scope {
        switch scope {
        case .everywhere:
            return .everywhere
        case .spaces:
            sanitization.downgradedSpaceWidgets += 1
            return .everywhere
        case .wallpapers(let ids):
            let portableIDs = ids.filter(isSafeWallpaperID)
            guard !portableIDs.isEmpty else { return .everywhere }
            portableIDs.forEach(collectWorkshopID)
            return .wallpapers(portableIDs)
        }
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
            if let clean = sanitizeSingleLayout(layout, seenLayoutIDs: &seenLayoutIDs, slots: &slots, sanitization: &sanitization) {
                clean.assignments.map(\.wallpaperID).forEach(collectWorkshopID)
                sanitized.append(clean)
            }
        }
        return sanitized
    }

    private static func sanitizeSingleLayout(
        _ layout: WallpaperDisplayLayout,
        seenLayoutIDs: inout Set<String>,
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SyncFolderSanitizationSummary
    ) -> WallpaperDisplayLayout? {
        guard isSafeIdentifier(layout.id),
              seenLayoutIDs.insert(layout.id.lowercased()).inserted,
              let validName = validatedRecordName(layout.name)
        else {
            sanitization.omittedUnsafeItems += 1
            return nil
        }
        let assignments = sanitizeLayoutAssignments(layout.assignments, slots: &slots, sanitization: &sanitization)
        guard !assignments.isEmpty else { return nil }
        return WallpaperDisplayLayout(id: layout.id, name: validName, assignments: assignments, autoApplyOnConnect: false)
    }

    private static func sanitizeLayoutAssignments(
        _ assignments: [WallpaperDisplayAssignment],
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SyncFolderSanitizationSummary
    ) -> [WallpaperDisplayAssignment] {
        var portable: [WallpaperDisplayAssignment] = []
        var seenSlots = Set<String>()
        for assignment in assignments {
            guard isSafeWallpaperID(assignment.wallpaperID) else {
                sanitization.omittedUnsafeItems += 1
                continue
            }
            let slot = slots.register(sourceKey: assignment.displayID, fallbackName: assignment.displayTitle)
            if seenSlots.insert(slot.slotID).inserted {
                portable.append(
                    WallpaperDisplayAssignment(displayID: slot.slotID, displayTitle: slot.name, wallpaperID: assignment.wallpaperID)
                )
            }
        }
        return portable
    }

    private static func sanitizeVideoTrims(
        _ videoTrims: [String: VideoTrimRange],
        sanitization: inout SyncFolderSanitizationSummary,
        collectWorkshopID: (String) -> Void
    ) -> [String: VideoTrimRange] {
        var sanitized: [String: VideoTrimRange] = [:]
        for (wallpaperID, range) in videoTrims {
            guard isSafeWallpaperID(wallpaperID),
                  let validated = try? VideoTrimRange(startSeconds: range.startSeconds, endSeconds: range.endSeconds)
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
            notes.append(String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."))
        }
        if summary.omittedImageWidgets > 0 {
            notes.append(String(localized: "Static image sticker widgets were omitted because sync snapshots do not copy media files."))
        }
        if summary.strippedPresetPaths > 0 {
            notes.append(String(localized: "Local file paths in property presets were cleared so private paths are not synced."))
        }
        if summary.strippedUserShortcutBindings > 0 {
            notes.append(String(localized: "Custom app and Apple Shortcut bindings in presets were cleared so they stay local to each Mac."))
        }
        return notes
    }
}
