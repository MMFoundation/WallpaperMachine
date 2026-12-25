import Foundation

extension SyncFolderService {
    // MARK: - Pull Plan Preparation (Merge vs Replace + Display Remapping)

    /// Builds a pure, in-place mutation plan for `preview` given `options` and `localState`.
    func preparePullPlan(
        preview: SyncFolderPullPreview,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) throws -> SyncFolderPullPlan {
        let snapshot = preview.snapshot
        let targetsByID = Dictionary(
            localState.displays.map { ($0.displayID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let resolveTarget: (String) -> SetupPackTargetDisplay? = { sourceID in
            if let explicit = options.displayMapping[sourceID] {
                return explicit.flatMap { targetsByID[$0] }
            }
            return preview.suggestedDisplayMapping[sourceID].flatMap { targetsByID[$0] }
        }

        var notes: [String] = []
        let favoritesResult = Self.planFavorites(snapshot, options: options, localState: localState)
        let collectionsAction = Self.planCollections(snapshot, options: options, localState: localState)
        let metadataAction = Self.planMetadata(snapshot, options: options, localState: localState)
        let playlistsAction = Self.planPlaylists(snapshot, options: options, localState: localState)
        let presetsAction = Self.planPresets(snapshot, options: options, localState: localState)
        let widgetsAction = Self.planWidgets(
            snapshot, options: options, localState: localState,
            resolveTarget: resolveTarget, notes: &notes
        )
        let layoutsAction = Self.planLayouts(
            snapshot, options: options, localState: localState,
            resolveTarget: resolveTarget, notes: &notes
        )
        let videoTrimsAction = Self.planVideoTrims(snapshot, options: options, localState: localState)
        let confirmedDownloads = options.queueMissingDownloadsConfirmed ? preview.missingWorkshopItems : []

        return SyncFolderPullPlan(
            favorites: favoritesResult,
            collections: collectionsAction,
            metadata: metadataAction,
            playlists: playlistsAction,
            presets: presetsAction,
            widgets: widgetsAction,
            layouts: layoutsAction,
            videoTrims: videoTrimsAction,
            confirmedDownloadWorkshopItems: confirmedDownloads,
            notes: notes
        )
    }

    private static func planFavorites(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> Set<String>? {
        guard options.selectedCategories.contains(.favorites) else { return nil }
        let incoming = Set(snapshot.favorites)
        switch options.conflictStrategy {
        case .merge: return localState.favorites.union(incoming)
        case .replace: return incoming
        }
    }

    private static func planCollections(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.CollectionsAction? {
        guard options.selectedCategories.contains(.collections) else { return nil }
        switch options.conflictStrategy {
        case .replace:
            return .init(
                replaceAll: true,
                collectionsToCreate: snapshot.collections,
                collectionsToUpdate: [],
                matchedExistingIDByIncomingID: [:]
            )
        case .merge:
            var toCreate: [WallpaperCollection] = []
            var toUpdate: [SyncFolderPullPlan.CollectionMergeUpdate] = []
            var matchedIDMap: [String: String] = [:]
            for incoming in snapshot.collections {
                if let match = matchCollection(incoming, in: localState.collections) {
                    matchedIDMap[incoming.id] = match.id
                    let existingMembers = Set(match.wallpaperIDs)
                    let additions = incoming.wallpaperIDs.filter { !existingMembers.contains($0) }
                    if !additions.isEmpty {
                        toUpdate.append(.init(existingID: match.id, addedWallpaperIDs: additions))
                    }
                } else {
                    toCreate.append(incoming)
                }
            }
            return .init(
                replaceAll: false,
                collectionsToCreate: toCreate,
                collectionsToUpdate: toUpdate,
                matchedExistingIDByIncomingID: matchedIDMap
            )
        }
    }

    private static func planMetadata(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.MetadataAction? {
        guard options.selectedCategories.contains(.metadata) else { return nil }
        switch options.conflictStrategy {
        case .replace:
            let toForget = Array(Set(localState.metadata.keys).subtracting(snapshot.metadata.keys)).sorted()
            return .init(keysToForget: toForget, entriesToWrite: snapshot.metadata)
        case .merge:
            var toWrite: [String: WallpaperMetadata] = [:]
            for (id, incoming) in snapshot.metadata {
                if let local = localState.metadata[id], !local.isEmpty {
                    let mergedTags = WallpaperMetadata.normalizedTags(local.customTags + incoming.customTags)
                    let merged = WallpaperMetadata(
                        customTags: mergedTags,
                        rating: local.rating ?? incoming.rating,
                        note: local.note ?? incoming.note,
                        excludedFromRotation: local.excludedFromRotation
                    )
                    if merged != local { toWrite[id] = merged }
                } else {
                    toWrite[id] = incoming
                }
            }
            return .init(keysToForget: [], entriesToWrite: toWrite)
        }
    }

    private static func planPlaylists(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.PlaylistsAction? {
        guard options.selectedCategories.contains(.playlists) else { return nil }
        switch options.conflictStrategy {
        case .replace:
            return .init(replaceAll: true, plansToCreate: snapshot.playlists)
        case .merge:
            let plansToCreate = snapshot.playlists.filter {
                matchPlan($0, in: localState.playlists) == nil
            }
            return .init(replaceAll: false, plansToCreate: plansToCreate)
        }
    }

    private static func planPresets(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.PresetsAction? {
        guard options.selectedCategories.contains(.presets) else { return nil }
        let incomingPresets = snapshot.presets.map(\.preset)
        switch options.conflictStrategy {
        case .replace:
            return .init(replaceAll: true, presetsToImport: incomingPresets)
        case .merge:
            let filtered = incomingPresets.filter { incoming in
                !localState.presets.contains { existing in
                    existing.wallpaperID == incoming.wallpaperID
                        && (existing.name.caseInsensitiveCompare(incoming.name) == .orderedSame
                            || (existing.properties == incoming.properties && existing.name == incoming.name))
                }
            }
            return .init(replaceAll: false, presetsToImport: filtered)
        }
    }

    private static func planWidgets(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState,
        resolveTarget: (String) -> SetupPackTargetDisplay?,
        notes: inout [String]
    ) -> SyncFolderPullPlan.WidgetsAction? {
        guard options.selectedCategories.contains(.widgets) else { return nil }
        var remappedWidgets: [DesktopWidget] = []
        var skippedWidgets = 0
        for raw in snapshot.widgets {
            if let remapped = PortableSetupCodec.remapImportedWidget(
                raw,
                clearImageAsset: true,
                explicitMapping: options.displayMapping,
                resolveTarget: resolveTarget
            ) {
                remappedWidgets.append(remapped)
            } else {
                skippedWidgets += 1
            }
        }
        if skippedWidgets > 0 {
            notes.append(
                String(localized: "Skipped \(skippedWidgets) widget(s) pinned to unmapped displays.")
            )
        }
        switch options.conflictStrategy {
        case .replace:
            return .init(
                replaceAll: true,
                widgets: Array(remappedWidgets.prefix(DesktopWidgetStore.limit))
            )
        case .merge:
            let filtered = remappedWidgets.filter { incoming in
                !localState.widgets.contains { existing in
                    existing.id == incoming.id || widgetContentMatches(existing, incoming)
                }
            }
            return .init(replaceAll: false, widgets: filtered)
        }
    }

    private static func planLayouts(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState,
        resolveTarget: (String) -> SetupPackTargetDisplay?,
        notes: inout [String]
    ) -> SyncFolderPullPlan.LayoutsAction? {
        guard options.selectedCategories.contains(.layouts) else { return nil }
        var remappedLayouts: [WallpaperDisplayLayout] = []
        var skippedLayouts = 0
        for raw in snapshot.layouts {
            let remapped = PortableSetupCodec.remapLayoutAssignments(
                raw.assignments, resolveTarget: resolveTarget
            )
            guard !remapped.isEmpty else {
                skippedLayouts += 1
                continue
            }
            remappedLayouts.append(
                WallpaperDisplayLayout(
                    id: raw.id,
                    name: raw.name,
                    assignments: remapped,
                    autoApplyOnConnect: false
                )
            )
        }
        if skippedLayouts > 0 {
            notes.append(
                String(localized: "Skipped \(skippedLayouts) display layout(s) with no mapped target displays.")
            )
        }
        switch options.conflictStrategy {
        case .replace:
            return .init(
                replaceAll: true,
                layoutsToSave: Array(remappedLayouts.prefix(WallpaperDisplayLayoutStore.limit))
            )
        case .merge:
            let filtered = remappedLayouts.filter { incoming in
                !localState.layouts.contains { existing in
                    existing.id == incoming.id
                        || existing.name.caseInsensitiveCompare(incoming.name) == .orderedSame
                        || (existing.name == incoming.name && existing.assignments == incoming.assignments)
                }
            }
            return .init(replaceAll: false, layoutsToSave: filtered)
        }
    }

    private static func planVideoTrims(
        _ snapshot: SyncFolderSnapshot,
        options: SyncFolderPullOptions,
        localState: SyncFolderLocalState
    ) -> SyncFolderPullPlan.VideoTrimsAction? {
        guard options.selectedCategories.contains(.videoTrims) else { return nil }
        switch options.conflictStrategy {
        case .replace:
            let toForget = Set(localState.videoTrims.keys).subtracting(snapshot.videoTrims.keys)
            return .init(keysToForget: toForget, rangesToSet: snapshot.videoTrims)
        case .merge:
            var toSet: [String: VideoTrimRange] = [:]
            for (id, range) in snapshot.videoTrims where localState.videoTrims[id] == nil {
                toSet[id] = range
            }
            return .init(keysToForget: [], rangesToSet: toSet)
        }
    }

    // MARK: - Diff Calculation

    static func computeDiffs(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState,
        suggestedDisplayMapping: [String: String]
    ) -> [SyncFolderCategoryDiff] {
        [
            diffFavorites(snapshot: snapshot, localState: localState),
            diffCollections(snapshot: snapshot, localState: localState),
            diffMetadata(snapshot: snapshot, localState: localState),
            diffPlaylists(snapshot: snapshot, localState: localState),
            diffPresets(snapshot: snapshot, localState: localState),
            diffWidgets(snapshot: snapshot, localState: localState, suggestedDisplayMapping: suggestedDisplayMapping),
            diffLayouts(snapshot: snapshot, localState: localState, suggestedDisplayMapping: suggestedDisplayMapping),
            diffVideoTrims(snapshot: snapshot, localState: localState),
        ]
    }

    private static func diffFavorites(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        let incomingFavs = Set(snapshot.favorites)
        let localFavs = localState.favorites
        return SyncFolderCategoryDiff(
            category: .favorites,
            incomingCount: incomingFavs.count,
            localCount: localFavs.count,
            addedCount: incomingFavs.subtracting(localFavs).count,
            updatedCount: 0,
            conflictingCount: 0,
            unchangedCount: incomingFavs.intersection(localFavs).count,
            localOnlyCount: localFavs.subtracting(incomingFavs).count
        )
    }

    private static func diffCollections(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var added = 0, updated = 0, conflicting = 0, unchanged = 0
        var matchedLocalIDs = Set<String>()
        for incoming in snapshot.collections {
            if let local = matchCollection(incoming, in: localState.collections) {
                matchedLocalIDs.insert(local.id)
                let incSet = Set(incoming.wallpaperIDs)
                let locSet = Set(local.wallpaperIDs)
                if incSet == locSet && incoming.name == local.name {
                    unchanged += 1
                } else if locSet.isSubset(of: incSet)
                    && incoming.name.caseInsensitiveCompare(local.name) == .orderedSame
                {
                    updated += 1
                } else {
                    conflicting += 1
                }
            } else {
                added += 1
            }
        }
        let localOnly = localState.collections.filter { !matchedLocalIDs.contains($0.id) }.count
        return SyncFolderCategoryDiff(
            category: .collections,
            incomingCount: snapshot.collections.count,
            localCount: localState.collections.count,
            addedCount: added,
            updatedCount: updated,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffMetadata(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var added = 0, updated = 0, conflicting = 0, unchanged = 0
        for (id, inc) in snapshot.metadata {
            guard let loc = localState.metadata[id], !loc.isEmpty else {
                added += 1
                continue
            }
            if loc == inc {
                unchanged += 1
            } else {
                let ratingConflict = loc.rating != nil && inc.rating != nil && loc.rating != inc.rating
                let noteConflict = loc.note != nil && inc.note != nil && loc.note != inc.note
                let excludedConflict = loc.excludedFromRotation != inc.excludedFromRotation
                if ratingConflict || noteConflict || excludedConflict {
                    conflicting += 1
                } else {
                    updated += 1
                }
            }
        }
        let localOnly = Set(localState.metadata.keys).subtracting(snapshot.metadata.keys).count
        return SyncFolderCategoryDiff(
            category: .metadata,
            incomingCount: snapshot.metadata.count,
            localCount: localState.metadata.count,
            addedCount: added,
            updatedCount: updated,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffPlaylists(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var added = 0, conflicting = 0, unchanged = 0
        var matchedLocalIDs = Set<String>()
        for incoming in snapshot.playlists {
            if let local = matchPlan(incoming, in: localState.playlists) {
                matchedLocalIDs.insert(local.id)
                var normInc = incoming.playlist
                var normLoc = local.playlist
                normInc.planID = nil
                normLoc.planID = nil
                if normInc == normLoc { unchanged += 1 } else { conflicting += 1 }
            } else {
                added += 1
            }
        }
        let localOnly = localState.playlists.filter { !matchedLocalIDs.contains($0.id) }.count
        return SyncFolderCategoryDiff(
            category: .playlists,
            incomingCount: snapshot.playlists.count,
            localCount: localState.playlists.count,
            addedCount: added,
            updatedCount: 0,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffPresets(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var added = 0, conflicting = 0, unchanged = 0
        var matchedLocalIDs = Set<String>()
        for incomingDoc in snapshot.presets {
            let inc = incomingDoc.preset
            if let exact = localState.presets.first(where: {
                $0.wallpaperID == inc.wallpaperID && $0.name == inc.name && $0.properties == inc.properties
            }) {
                matchedLocalIDs.insert(exact.id)
                unchanged += 1
            } else if let sameName = localState.presets.first(where: {
                $0.wallpaperID == inc.wallpaperID && $0.name.caseInsensitiveCompare(inc.name) == .orderedSame
            }) {
                matchedLocalIDs.insert(sameName.id)
                conflicting += 1
            } else {
                added += 1
            }
        }
        let localOnly = localState.presets.filter { !matchedLocalIDs.contains($0.id) }.count
        return SyncFolderCategoryDiff(
            category: .presets,
            incomingCount: snapshot.presets.count,
            localCount: localState.presets.count,
            addedCount: added,
            updatedCount: 0,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffWidgets(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState,
        suggestedDisplayMapping: [String: String]
    ) -> SyncFolderCategoryDiff {
        let targetsByID = Dictionary(
            localState.displays.map { ($0.displayID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var added = 0, conflicting = 0, unchanged = 0
        var matchedLocalIDs = Set<String>()
        for rawIncoming in snapshot.widgets {
            var incoming = rawIncoming
            if case .display(let sourceID, _) = incoming.placement {
                if let mappedID = suggestedDisplayMapping[sourceID], let target = targetsByID[mappedID] {
                    incoming.placement = PortableSetupCodec.localWidgetPlacement(for: target)
                } else {
                    incoming.placement = .main
                }
            }
            if let byID = localState.widgets.first(where: { $0.id == incoming.id }) {
                matchedLocalIDs.insert(byID.id)
                if widgetContentMatches(byID, incoming) { unchanged += 1 } else { conflicting += 1 }
            } else if let byContent = localState.widgets.first(where: { widgetContentMatches($0, incoming) }) {
                matchedLocalIDs.insert(byContent.id)
                unchanged += 1
            } else {
                added += 1
            }
        }
        let localOnly = localState.widgets.filter { !matchedLocalIDs.contains($0.id) }.count
        return SyncFolderCategoryDiff(
            category: .widgets,
            incomingCount: snapshot.widgets.count,
            localCount: localState.widgets.count,
            addedCount: added,
            updatedCount: 0,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffLayouts(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState,
        suggestedDisplayMapping: [String: String]
    ) -> SyncFolderCategoryDiff {
        var added = 0, conflicting = 0, unchanged = 0
        var matchedLocalIDs = Set<String>()
        for incoming in snapshot.layouts {
            if let local = localState.layouts.first(where: { $0.id == incoming.id })
                ?? localState.layouts.first(where: { $0.name.caseInsensitiveCompare(incoming.name) == .orderedSame })
            {
                matchedLocalIDs.insert(local.id)
                let remappedPairs = Set(
                    incoming.assignments.map { assignment in
                        let mapped = suggestedDisplayMapping[assignment.displayID] ?? assignment.displayID
                        return "\(mapped)=\(assignment.wallpaperID)"
                    }
                )
                let localPairs = Set(local.assignments.map { "\($0.displayID)=\($0.wallpaperID)" })
                if remappedPairs == localPairs { unchanged += 1 } else { conflicting += 1 }
            } else {
                added += 1
            }
        }
        let localOnly = localState.layouts.filter { !matchedLocalIDs.contains($0.id) }.count
        return SyncFolderCategoryDiff(
            category: .layouts,
            incomingCount: snapshot.layouts.count,
            localCount: localState.layouts.count,
            addedCount: added,
            updatedCount: 0,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    private static func diffVideoTrims(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var added = 0, conflicting = 0, unchanged = 0
        for (id, inc) in snapshot.videoTrims {
            if let loc = localState.videoTrims[id] {
                if loc == inc { unchanged += 1 } else { conflicting += 1 }
            } else {
                added += 1
            }
        }
        let localOnly = Set(localState.videoTrims.keys).subtracting(snapshot.videoTrims.keys).count
        return SyncFolderCategoryDiff(
            category: .videoTrims,
            incomingCount: snapshot.videoTrims.count,
            localCount: localState.videoTrims.count,
            addedCount: added,
            updatedCount: 0,
            conflictingCount: conflicting,
            unchangedCount: unchanged,
            localOnlyCount: localOnly
        )
    }

    // MARK: - Matching & Reference Helpers

    static func matchCollection(
        _ incoming: WallpaperCollection,
        in existing: [WallpaperCollection]
    ) -> WallpaperCollection? {
        if let byID = existing.first(where: { $0.id == incoming.id }) { return byID }
        let trimmed = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return existing.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    static func matchPlan(
        _ incoming: PlaylistPlan,
        in existing: [PlaylistPlan]
    ) -> PlaylistPlan? {
        if let byID = existing.first(where: { $0.id == incoming.id }) { return byID }
        let trimmed = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return existing.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    static func widgetContentMatches(_ lhs: DesktopWidget, _ rhs: DesktopWidget) -> Bool {
        var a = lhs
        var b = rhs
        a.id = ""
        b.id = ""
        if case .display(let uuid, _) = a.placement { a.placement = .display(uuid: uuid, name: "") }
        if case .display(let uuid, _) = b.placement { b.placement = .display(uuid: uuid, name: "") }
        return a == b
    }

    static func allReferencedWorkshopItems(in snapshot: SyncFolderSnapshot) -> [SetupPackWorkshopItem] {
        var byID: [String: SetupPackWorkshopItem] = [:]
        var orderedIDs: [String] = []
        func register(_ rawID: String, title: String? = nil) {
            guard let id = SetupPackService.validatedWorkshopID(rawID) else { return }
            if var existing = byID[id] {
                if existing.title == nil, let title { existing.title = title; byID[id] = existing }
            } else {
                byID[id] = SetupPackWorkshopItem(id: id, title: title)
                orderedIDs.append(id)
            }
        }
        for item in snapshot.workshopItems { register(item.id, title: item.title) }
        snapshot.favorites.forEach { register($0) }
        snapshot.collections.forEach { $0.wallpaperIDs.forEach { register($0) } }
        snapshot.metadata.keys.forEach { register($0) }
        for plan in snapshot.playlists {
            plan.playlist.wallpaperIDs.forEach { register($0) }
            if let day = plan.playlist.dayWallpaperID { register(day) }
            if let night = plan.playlist.nightWallpaperID { register(night) }
        }
        snapshot.presets.forEach { register($0.preset.wallpaperID) }
        for widget in snapshot.widgets {
            if case .wallpapers(let ids) = widget.scope { ids.forEach { register($0) } }
        }
        for layout in snapshot.layouts {
            layout.assignments.forEach { register($0.wallpaperID) }
        }
        snapshot.videoTrims.keys.forEach { register($0) }
        return orderedIDs.compactMap { byID[$0] }
    }

    static func allReferencedDisplays(in snapshot: SyncFolderSnapshot) -> [SetupPackDisplayDescriptor] {
        PortableSetupCodec.referencedDisplays(
            base: snapshot.displays,
            layouts: snapshot.layouts,
            widgets: snapshot.widgets,
            treatDisplayOneAsPrimary: true
        )
    }
}
