import Foundation

extension SyncFolderService {
    private struct PullPlanInput {
        let preview: SyncFolderPullPreview
        let options: SyncFolderPullOptions
        let localState: SyncFolderLocalState
        let mapping: PortableDisplayMapping
    }

    private struct DisplayRemappedCategorySpec<Record> {
        let category: SyncFolderCategory
        let incoming: [Record]
        let existing: [Record]
        let replaceLimit: Int
        let remap: (Record) -> Record?
        let matchesExisting: (Record, [Record]) -> Bool
        let skippedMessage: (Int) -> String
    }

    /// Builds a pure, in-place mutation plan for `preview` given `options` and `localState`.
    func preparePullPlan(
        preview: SyncFolderPullPreview,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) throws -> SyncFolderPullPlan {
        var preview = preview
        var options = options
        var notes: [String] = []
        // Only IDs explicitly indexed by the sending Mac represent Workshop
        // projects. Numeric local settings continue to sync as local settings.
        let occupied = localState.installedWallpaperIDs.subtracting(localState.verifiedWorkshopIDs)
        let conflicts = occupied.intersection(preview.snapshot.workshopItems.map(\.id))
            .subtracting(preview.conflictingWorkshopItems.map(\.id))
        if !preview.conflictingWorkshopItems.isEmpty || !conflicts.isEmpty {
            notes.append(PortableWorkshopInventory.conflictNote)
        }
        let newlyAffected = preview.snapshot.excludeWorkshopConflicts(conflicts)
        let affected = preview.categoriesWithIDConflicts.union(newlyAffected)
        // A filtered snapshot is incomplete. Replace must not interpret those
        // omissions as instructions to delete the recipient's own settings.
        if options.conflictStrategy == .replace, !options.selectedCategories.isDisjoint(with: affected) {
            options.selectedCategories.subtract(affected)
            notes.append(Self.conflictReplacementNote)
        }
        let snapshot = preview.snapshot
        let mapping = PortableDisplayMapping(
            sources: preview.sourceDisplays, targets: localState.displays,
            suggested: preview.suggestedDisplayMapping, chosen: options.displayMapping
        )
        let input = PullPlanInput(preview: preview, options: options, localState: localState, mapping: mapping)
        let collectionIDs = Self.collectionIDs(for: input)
        let playlists = Self.planPlaylists(input, collectionIDs: collectionIDs, notes: &notes)
        let collections = Self.planCollections(input, collectionIDs: collectionIDs, playlists: playlists, notes: &notes)
        let widgetsAction = Self.planWidgets(input, notes: &notes)
        let layoutsAction = Self.planLayouts(input, notes: &notes)
        let confirmedDownloads = options.queueMissingDownloadsConfirmed ? preview.missingWorkshopItems : []

        return SyncFolderPullPlan(
            favorites: Self.planFavorites(snapshot, options: options, localState: localState),
            collections: collections,
            metadata: Self.planMetadata(snapshot, options: options, localState: localState),
            playlists: playlists,
            presets: Self.planPresets(snapshot, options: options, localState: localState),
            widgets: widgetsAction,
            layouts: layoutsAction,
            videoTrims: Self.planVideoTrims(snapshot, options: options, localState: localState),
            confirmedDownloadWorkshopItems: confirmedDownloads,
            notes: notes
        )
    }

    static var conflictReplacementNote: String {
        String(localized: "Categories with wallpaper ID conflicts will stay unchanged. Choose Merge to import the other entries in those categories.")
    }

    private static func planFavorites(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> Set<String>? {
        guard options.selectedCategories.contains(.favorites) else { return nil }
        let incoming = Set(snapshot.favorites)
        return options.conflictStrategy == .merge ? localState.favorites.union(incoming) : incoming
    }

    /// Match exact IDs before claiming any names, even when the exact match comes later in
    /// the source. Two records with the same name must never acquire the same local identity.
    static func matchingLocalIDs<Record: Identifiable>(
        _ incoming: [Record], existing: [Record], name: KeyPath<Record, String>
    ) -> [String: String] where Record.ID == String {
        let localIDs = Set(existing.map(\.id))
        var matched: [String: String] = [:]
        for item in incoming where localIDs.contains(item.id) { matched[item.id] = item.id }
        var used = Set(matched.values)
        for item in incoming where matched[item.id] == nil {
            let title = item[keyPath: name]
            if let local = existing.first(where: {
                !used.contains($0.id) && $0[keyPath: name].caseInsensitiveCompare(title) == .orderedSame
            }) {
                matched[item.id] = local.id
                used.insert(local.id)
            }
        }
        return matched
    }

    /// Resolve a playlist's source even when the user selected only Saved playlists. New
    /// collections get a local ID here so the collection and its playlists agree before any write.
    private static func collectionIDs(for input: PullPlanInput) -> [String: String] {
        guard !input.options.selectedCategories.isDisjoint(with: [.collections, .playlists]) else { return [:] }
        let incoming = input.preview.snapshot.collections
        let local = input.localState.collections
        var ids = matchingLocalIDs(incoming, existing: local, name: \.name)
        if input.options.selectedCategories.contains(.collections) {
            for item in incoming where ids[item.id] == nil { ids[item.id] = UUID().uuidString }
        }
        // A playlist may refer to an existing local ID without a matching source record.
        for item in local where ids[item.id] == nil { ids[item.id] = item.id }
        return ids
    }

    private static func planCollections(
        _ input: PullPlanInput,
        collectionIDs: [String: String],
        playlists: SyncFolderPullPlan.PlaylistsAction?,
        notes: inout [String]
    ) -> SyncFolderPullPlan.CollectionsAction? {
        guard input.options.selectedCategories.contains(.collections) else { return nil }
        let incoming = input.preview.snapshot.collections.map { item in
            WallpaperCollection(id: collectionIDs[item.id] ?? item.id, name: item.name, wallpaperIDs: item.wallpaperIDs)
        }
        if input.options.conflictStrategy == .merge {
            return mergeCollectionsPlan(incoming: incoming, existing: input.localState.collections)
        }

        var needed = input.localState.activeCollectionIDs
        if playlists?.replaceAll != true {
            needed.formUnion(input.localState.playlists.compactMap(\.playlist.collectionID))
        }
        needed.formUnion(playlists?.plansToCreate.compactMap(\.playlist.collectionID) ?? [])
        needed.subtract(incoming.map(\.id))
        let kept = input.localState.collections.filter { needed.contains($0.id) }
        if !kept.isEmpty {
            notes.append(String(localized: "Kept local collections still used by playlists."))
        }
        return .init(replaceAll: true, collectionsToCreate: incoming + kept, collectionsToUpdate: [])
    }

    private static func mergeCollectionsPlan(
        incoming: [WallpaperCollection], existing: [WallpaperCollection]
    ) -> SyncFolderPullPlan.CollectionsAction {
        var toCreate: [WallpaperCollection] = []
        var toUpdate: [SyncFolderPullPlan.CollectionMergeUpdate] = []
        for item in incoming {
            guard let match = existing.first(where: { $0.id == item.id }) else {
                toCreate.append(item)
                continue
            }
            let members = Set(match.wallpaperIDs)
            let additions = item.wallpaperIDs.filter { !members.contains($0) }
            if !additions.isEmpty {
                toUpdate.append(.init(existingID: match.id, addedWallpaperIDs: additions))
            }
        }
        return .init(replaceAll: false, collectionsToCreate: toCreate, collectionsToUpdate: toUpdate)
    }

    private static func planMetadata(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.MetadataAction? {
        guard options.selectedCategories.contains(.metadata) else { return nil }
        if options.conflictStrategy == .replace {
            let toForget = Array(Set(localState.metadata.keys).subtracting(snapshot.metadata.keys)).sorted()
            return .init(keysToForget: toForget, entriesToWrite: snapshot.metadata)
        }
        return mergeMetadataPlan(incoming: snapshot.metadata, existing: localState.metadata)
    }

    private static func mergeMetadataPlan(
        incoming: [String: WallpaperMetadata],
        existing: [String: WallpaperMetadata]
    ) -> SyncFolderPullPlan.MetadataAction {
        var toWrite: [String: WallpaperMetadata] = [:]
        for (id, entry) in incoming {
            if let updated = mergedMetadataEntry(incoming: entry, local: existing[id]) {
                toWrite[id] = updated
            }
        }
        return .init(keysToForget: [], entriesToWrite: toWrite)
    }

    private static func mergedMetadataEntry(
        incoming: WallpaperMetadata,
        local: WallpaperMetadata?
    ) -> WallpaperMetadata? {
        guard let local, !local.isEmpty else { return incoming }
        let merged = WallpaperMetadata(
            customTags: WallpaperMetadata.normalizedTags(local.customTags + incoming.customTags),
            rating: local.rating ?? incoming.rating,
            note: local.note ?? incoming.note,
            excludedFromRotation: local.excludedFromRotation
        )
        return merged == local ? nil : merged
    }

    private static func planPlaylists(
        _ input: PullPlanInput, collectionIDs: [String: String], notes: inout [String]
    ) -> SyncFolderPullPlan.PlaylistsAction? {
        guard input.options.selectedCategories.contains(.playlists) else { return nil }
        let replacing = input.options.conflictStrategy == .replace
        let incoming = input.preview.snapshot.playlists
        let matches = matchingLocalIDs(incoming, existing: input.localState.playlists, name: \.name)
        var resolved: [PlaylistPlan] = []
        var missingCollection = false
        for item in incoming where replacing || matches[item.id] == nil {
            var playlist = item.playlist
            playlist.planID = nil
            playlist.collectionID = playlist.collectionID.flatMap { collectionIDs[$0] }
            guard playlist.source != .collection || playlist.collectionID != nil else {
                missingCollection = true
                continue
            }
            resolved.append(PlaylistPlan(id: matches[item.id] ?? UUID().uuidString, name: item.name, playlist: playlist))
        }
        if missingCollection {
            if replacing {
                notes.append(String(localized: "Saved playlists were left unchanged because a required collection is missing."))
                return nil
            }
            notes.append(String(localized: "Skipped playlists whose collections are missing."))
        }
        return .init(replaceAll: replacing, plansToCreate: resolved)
    }

    private static func planPresets(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.PresetsAction? {
        guard options.selectedCategories.contains(.presets) else { return nil }
        let incomingPresets = snapshot.presets.map(\.preset)
        if options.conflictStrategy == .replace {
            return .init(replaceAll: true, presetsToImport: incomingPresets)
        }
        let filtered = incomingPresets.filter { !presetConflictsWithLocal($0, existing: localState.presets) }
        return .init(replaceAll: false, presetsToImport: filtered)
    }

    private static func presetConflictsWithLocal(
        _ incoming: WallpaperPropertyPreset,
        existing: [WallpaperPropertyPreset]
    ) -> Bool {
        existing.contains { local in
            guard local.wallpaperID == incoming.wallpaperID else { return false }
            return local.name.caseInsensitiveCompare(incoming.name) == .orderedSame
        }
    }

    private static func planDisplayRemappedRecords<Record>(
        _ spec: DisplayRemappedCategorySpec<Record>,
        options: SyncFolderPullOptions,
        notes: inout [String]
    ) -> (replaceAll: Bool, records: [Record])? {
        guard options.selectedCategories.contains(spec.category) else { return nil }
        var remapped: [Record] = []
        var skipped = 0
        for raw in spec.incoming {
            if let item = spec.remap(raw) {
                remapped.append(item)
            } else {
                skipped += 1
            }
        }
        if skipped > 0 {
            notes.append(spec.skippedMessage(skipped))
        }
        if options.conflictStrategy == .replace {
            // Preserve local records when every incoming mapping was skipped. Replace still
            // clears an explicitly selected category that was empty in the source snapshot.
            if skipped > 0 && remapped.isEmpty { return nil }
            return (true, Array(remapped.prefix(spec.replaceLimit)))
        }
        return (false, remapped.filter { !spec.matchesExisting($0, spec.existing) })
    }

    private static func planWidgets(
        _ input: PullPlanInput,
        notes: inout [String]
    ) -> SyncFolderPullPlan.WidgetsAction? {
        let snapshot = input.preview.snapshot
        // A source containing only non-portable image stickers exports an empty widget list.
        if snapshot.widgets.isEmpty, (snapshot.sanitization?.omittedImageWidgets ?? 0) > 0 { return nil }
        let spec = DisplayRemappedCategorySpec<DesktopWidget>(
            category: .widgets,
            incoming: input.preview.snapshot.widgets,
            existing: input.localState.widgets,
            replaceLimit: DesktopWidgetStore.limit,
            remap: { PortableSetupCodec.remapImportedWidget($0, mapping: input.mapping) },
            matchesExisting: widgetMatchesAny,
            skippedMessage: { String(localized: "Skipped \($0) widget(s) pinned to unmapped displays.") }
        )
        return planDisplayRemappedRecords(spec, options: input.options, notes: &notes).map {
            SyncFolderPullPlan.WidgetsAction(replaceAll: $0.replaceAll, widgets: $0.records)
        }
    }

    private static func widgetMatchesAny(_ incoming: DesktopWidget, in existing: [DesktopWidget]) -> Bool {
        existing.contains { local in
            local.id == incoming.id || widgetContentMatches(local, incoming)
        }
    }

    private static func planLayouts(
        _ input: PullPlanInput,
        notes: inout [String]
    ) -> SyncFolderPullPlan.LayoutsAction? {
        let spec = DisplayRemappedCategorySpec<WallpaperDisplayLayout>(
            category: .layouts,
            incoming: input.preview.snapshot.layouts,
            existing: input.localState.layouts,
            replaceLimit: WallpaperDisplayLayoutStore.limit,
            remap: { remapSingleLayout($0, mapping: input.mapping) },
            matchesExisting: layoutMatchesAny,
            skippedMessage: { String(localized: "Skipped \($0) display layout(s) with no mapped target displays.") }
        )
        return planDisplayRemappedRecords(spec, options: input.options, notes: &notes).map {
            SyncFolderPullPlan.LayoutsAction(replaceAll: $0.replaceAll, layoutsToSave: $0.records)
        }
    }

    private static func remapSingleLayout(
        _ raw: WallpaperDisplayLayout,
        mapping: PortableDisplayMapping
    ) -> WallpaperDisplayLayout? {
        let assignments = PortableSetupCodec.remapLayoutAssignments(raw.assignments, mapping: mapping)
        guard !assignments.isEmpty else { return nil }
        return WallpaperDisplayLayout(id: raw.id, name: raw.name, assignments: assignments, autoApplyOnConnect: false)
    }

    private static func layoutMatchesAny(
        _ incoming: WallpaperDisplayLayout,
        in existing: [WallpaperDisplayLayout]
    ) -> Bool {
        existing.contains { local in
            if local.id == incoming.id { return true }
            return local.name.caseInsensitiveCompare(incoming.name) == .orderedSame
        }
    }

    private static func planVideoTrims(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.VideoTrimsAction? {
        guard options.selectedCategories.contains(.videoTrims) else { return nil }
        if options.conflictStrategy == .replace {
            let toForget = Set(localState.videoTrims.keys).subtracting(snapshot.videoTrims.keys)
            return .init(keysToForget: toForget, rangesToSet: snapshot.videoTrims)
        }
        let toSet = snapshot.videoTrims.filter { localState.videoTrims[$0.key] == nil }
        return .init(keysToForget: [], rangesToSet: toSet)
    }
}

extension SyncFolderSnapshot {
    /// Drop settings that would bind an incoming Workshop ID to a different
    /// local project. Remember each affected category for non-destructive Replace.
    mutating func excludeWorkshopConflicts(_ ids: Set<String>) -> Set<SyncFolderCategory> {
        guard !ids.isEmpty else { return [] }
        let original = self
        let conflicts = PortableWallpaperConflicts(ids: ids)
        favorites.removeAll(where: ids.contains)
        metadata = metadata.filter { !ids.contains($0.key) }
        videoTrims = videoTrims.filter { !ids.contains($0.key) }
        presets.removeAll { ids.contains($0.preset.wallpaperID) }
        widgets = widgets.compactMap(conflicts.widget)
        layouts = layouts.compactMap(conflicts.layout)

        var omittedCollections = Set<String>()
        collections = collections.compactMap { collection in
            var filtered = collection
            filtered.wallpaperIDs.removeAll(where: ids.contains)
            if filtered.wallpaperIDs.isEmpty, !collection.wallpaperIDs.isEmpty {
                omittedCollections.insert(collection.id)
                return nil
            }
            return filtered
        }
        playlists = playlists.compactMap { plan in
            let value = plan.playlist
            if let day = value.dayWallpaperID, ids.contains(day) { return nil }
            if let night = value.nightWallpaperID, ids.contains(night) { return nil }
            if let collection = value.collectionID, omittedCollections.contains(collection) { return nil }
            var filtered = plan
            filtered.playlist.wallpaperIDs.removeAll(where: ids.contains)
            if filtered.playlist.wallpaperIDs.isEmpty, !value.wallpaperIDs.isEmpty { return nil }
            return filtered
        }

        var affected = Set<SyncFolderCategory>()
        if favorites != original.favorites { affected.insert(.favorites) }
        if collections != original.collections { affected.insert(.collections) }
        if metadata != original.metadata { affected.insert(.metadata) }
        if playlists != original.playlists { affected.insert(.playlists) }
        if presets != original.presets { affected.insert(.presets) }
        if widgets != original.widgets { affected.insert(.widgets) }
        if layouts != original.layouts { affected.insert(.layouts) }
        if videoTrims != original.videoTrims { affected.insert(.videoTrims) }
        return affected
    }
}
