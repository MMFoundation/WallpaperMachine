import Foundation

extension SyncFolderService {
    private struct PullTargetResolver {
        let explicitMapping: [String: String?]
        let resolveTarget: (String) -> SetupPackTargetDisplay?
    }

    private struct PullPlanInput {
        let preview: SyncFolderPullPreview
        let options: SyncFolderPullOptions
        let localState: SyncFolderLocalState
        let resolver: PullTargetResolver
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
        let snapshot = preview.snapshot
        let resolver = Self.makePullTargetResolver(preview: preview, options: options, displays: localState.displays)
        let input = PullPlanInput(preview: preview, options: options, localState: localState, resolver: resolver)
        var notes: [String] = []
        let widgetsAction = Self.planWidgets(input, notes: &notes)
        let layoutsAction = Self.planLayouts(input, notes: &notes)
        let confirmedDownloads = options.queueMissingDownloadsConfirmed ? preview.missingWorkshopItems : []

        return SyncFolderPullPlan(
            favorites: Self.planFavorites(snapshot, options: options, localState: localState),
            collections: Self.planCollections(snapshot, options: options, localState: localState),
            metadata: Self.planMetadata(snapshot, options: options, localState: localState),
            playlists: Self.planPlaylists(snapshot, options: options, localState: localState),
            presets: Self.planPresets(snapshot, options: options, localState: localState),
            widgets: widgetsAction,
            layouts: layoutsAction,
            videoTrims: Self.planVideoTrims(snapshot, options: options, localState: localState),
            confirmedDownloadWorkshopItems: confirmedDownloads,
            notes: notes
        )
    }

    private static func makePullTargetResolver(
        preview: SyncFolderPullPreview,
        options: SyncFolderPullOptions,
        displays: [SetupPackTargetDisplay]
    ) -> PullTargetResolver {
        let targetsByID = Dictionary(displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        return PullTargetResolver(
            explicitMapping: options.displayMapping,
            resolveTarget: { sourceID in
                if let explicit = options.displayMapping[sourceID] {
                    return explicit.flatMap { targetsByID[$0] }
                }
                return preview.suggestedDisplayMapping[sourceID].flatMap { targetsByID[$0] }
            }
        )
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

    private static func planCollections(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.CollectionsAction? {
        guard options.selectedCategories.contains(.collections) else { return nil }
        if options.conflictStrategy == .replace {
            return .init(
                replaceAll: true,
                collectionsToCreate: snapshot.collections,
                collectionsToUpdate: [],
                matchedExistingIDByIncomingID: [:]
            )
        }
        return mergeCollectionsPlan(incomingCollections: snapshot.collections, existing: localState.collections)
    }

    private static func mergeCollectionsPlan(
        incomingCollections: [WallpaperCollection],
        existing: [WallpaperCollection]
    ) -> SyncFolderPullPlan.CollectionsAction {
        var toCreate: [WallpaperCollection] = []
        var toUpdate: [SyncFolderPullPlan.CollectionMergeUpdate] = []
        var matchedIDMap: [String: String] = [:]
        for incoming in incomingCollections {
            guard let match = matchCollection(incoming, in: existing) else {
                toCreate.append(incoming)
                continue
            }
            matchedIDMap[incoming.id] = match.id
            let additions = addedCollectionMembers(incoming: incoming, existing: match)
            if !additions.isEmpty {
                toUpdate.append(.init(existingID: match.id, addedWallpaperIDs: additions))
            }
        }
        return .init(
            replaceAll: false,
            collectionsToCreate: toCreate,
            collectionsToUpdate: toUpdate,
            matchedExistingIDByIncomingID: matchedIDMap
        )
    }

    private static func addedCollectionMembers(
        incoming: WallpaperCollection,
        existing: WallpaperCollection
    ) -> [String] {
        let existingMembers = Set(existing.wallpaperIDs)
        return incoming.wallpaperIDs.filter { !existingMembers.contains($0) }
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
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.PlaylistsAction? {
        guard options.selectedCategories.contains(.playlists) else { return nil }
        if options.conflictStrategy == .replace {
            return .init(replaceAll: true, plansToCreate: snapshot.playlists)
        }
        let plansToCreate = snapshot.playlists.filter { matchPlan($0, in: localState.playlists) == nil }
        return .init(replaceAll: false, plansToCreate: plansToCreate)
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
            return (true, Array(remapped.prefix(spec.replaceLimit)))
        }
        return (false, remapped.filter { !spec.matchesExisting($0, spec.existing) })
    }

    private static func planWidgets(
        _ input: PullPlanInput,
        notes: inout [String]
    ) -> SyncFolderPullPlan.WidgetsAction? {
        let widgetOptions = PortableWidgetRemapOptions(
            clearImageAsset: true,
            explicitMapping: input.resolver.explicitMapping
        )
        let spec = DisplayRemappedCategorySpec<DesktopWidget>(
            category: .widgets,
            incoming: input.preview.snapshot.widgets,
            existing: input.localState.widgets,
            replaceLimit: DesktopWidgetStore.limit,
            remap: { PortableSetupCodec.remapImportedWidget($0, options: widgetOptions, resolveTarget: input.resolver.resolveTarget) },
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
            remap: { remapSingleLayout($0, resolver: input.resolver) },
            matchesExisting: layoutMatchesAny,
            skippedMessage: { String(localized: "Skipped \($0) display layout(s) with no mapped target displays.") }
        )
        return planDisplayRemappedRecords(spec, options: input.options, notes: &notes).map {
            SyncFolderPullPlan.LayoutsAction(replaceAll: $0.replaceAll, layoutsToSave: $0.records)
        }
    }

    private static func remapSingleLayout(
        _ raw: WallpaperDisplayLayout,
        resolver: PullTargetResolver
    ) -> WallpaperDisplayLayout? {
        let assignments = PortableSetupCodec.remapLayoutAssignments(raw.assignments, resolveTarget: resolver.resolveTarget)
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
