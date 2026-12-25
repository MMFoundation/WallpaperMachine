import Foundation

extension SyncFolderService {
    private struct DiffAccumulator {
        var added = 0
        var updated = 0
        var conflicting = 0
        var unchanged = 0
        var matchedLocalIDs = Set<String>()

        func build(
            category: SyncFolderCategory,
            incomingCount: Int,
            localCount: Int,
            localOnlyCount: Int
        ) -> SyncFolderCategoryDiff {
            SyncFolderCategoryDiff(
                category: category,
                incomingCount: incomingCount,
                localCount: localCount,
                addedCount: added,
                updatedCount: updated,
                conflictingCount: conflicting,
                unchangedCount: unchanged,
                localOnlyCount: localOnlyCount
            )
        }
    }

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
        var counts = DiffAccumulator()
        var matchedLocalIDs = Set<String>()
        for incoming in snapshot.collections {
            classifyCollectionDiff(incoming, existing: localState.collections, matchedLocalIDs: &matchedLocalIDs, counts: &counts)
        }
        let localOnly = localState.collections.filter { !matchedLocalIDs.contains($0.id) }.count
        return counts.build(
            category: .collections,
            incomingCount: snapshot.collections.count,
            localCount: localState.collections.count,
            localOnlyCount: localOnly
        )
    }

    private static func classifyCollectionDiff(
        _ incoming: WallpaperCollection,
        existing: [WallpaperCollection],
        matchedLocalIDs: inout Set<String>,
        counts: inout DiffAccumulator
    ) {
        guard let local = matchCollection(incoming, in: existing) else {
            counts.added += 1
            return
        }
        matchedLocalIDs.insert(local.id)
        let incSet = Set(incoming.wallpaperIDs)
        let locSet = Set(local.wallpaperIDs)
        if incSet == locSet, incoming.name == local.name {
            counts.unchanged += 1
        } else if locSet.isSubset(of: incSet), incoming.name.caseInsensitiveCompare(local.name) == .orderedSame {
            counts.updated += 1
        } else {
            counts.conflicting += 1
        }
    }

    private static func diffMetadata(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var counts = DiffAccumulator()
        for (id, incoming) in snapshot.metadata {
            classifyMetadataDiff(incoming: incoming, local: localState.metadata[id], counts: &counts)
        }
        let localOnly = Set(localState.metadata.keys).subtracting(snapshot.metadata.keys).count
        return counts.build(
            category: .metadata,
            incomingCount: snapshot.metadata.count,
            localCount: localState.metadata.count,
            localOnlyCount: localOnly
        )
    }

    private static func classifyMetadataDiff(
        incoming: WallpaperMetadata,
        local: WallpaperMetadata?,
        counts: inout DiffAccumulator
    ) {
        guard let local, !local.isEmpty else {
            counts.added += 1
            return
        }
        if local == incoming {
            counts.unchanged += 1
        } else if hasMetadataScalarConflict(local: local, incoming: incoming) {
            counts.conflicting += 1
        } else {
            counts.updated += 1
        }
    }

    private static func hasMetadataScalarConflict(
        local: WallpaperMetadata,
        incoming: WallpaperMetadata
    ) -> Bool {
        if let localRating = local.rating, let incomingRating = incoming.rating, localRating != incomingRating {
            return true
        }
        if let localNote = local.note, let incomingNote = incoming.note, localNote != incomingNote {
            return true
        }
        return local.excludedFromRotation != incoming.excludedFromRotation
    }

    private static func diffPlaylists(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var counts = DiffAccumulator()
        var matchedLocalIDs = Set<String>()
        for incoming in snapshot.playlists {
            classifyPlaylistDiff(incoming, existing: localState.playlists, matchedLocalIDs: &matchedLocalIDs, counts: &counts)
        }
        let localOnly = localState.playlists.filter { !matchedLocalIDs.contains($0.id) }.count
        return counts.build(
            category: .playlists,
            incomingCount: snapshot.playlists.count,
            localCount: localState.playlists.count,
            localOnlyCount: localOnly
        )
    }

    private static func classifyPlaylistDiff(
        _ incoming: PlaylistPlan,
        existing: [PlaylistPlan],
        matchedLocalIDs: inout Set<String>,
        counts: inout DiffAccumulator
    ) {
        guard let local = matchPlan(incoming, in: existing) else {
            counts.added += 1
            return
        }
        matchedLocalIDs.insert(local.id)
        var normInc = incoming.playlist
        var normLoc = local.playlist
        normInc.planID = nil
        normLoc.planID = nil
        if normInc == normLoc { counts.unchanged += 1 } else { counts.conflicting += 1 }
    }

    private static func diffPresets(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var counts = DiffAccumulator()
        var matchedLocalIDs = Set<String>()
        for incomingDoc in snapshot.presets {
            classifyPresetDiff(incomingDoc.preset, existing: localState.presets, matchedLocalIDs: &matchedLocalIDs, counts: &counts)
        }
        let localOnly = localState.presets.filter { !matchedLocalIDs.contains($0.id) }.count
        return counts.build(
            category: .presets,
            incomingCount: snapshot.presets.count,
            localCount: localState.presets.count,
            localOnlyCount: localOnly
        )
    }

    private static func classifyPresetDiff(
        _ incoming: WallpaperPropertyPreset,
        existing: [WallpaperPropertyPreset],
        matchedLocalIDs: inout Set<String>,
        counts: inout DiffAccumulator
    ) {
        if let exact = existing.first(where: { isExactPresetMatch($0, incoming) }) {
            matchedLocalIDs.insert(exact.id)
            counts.unchanged += 1
        } else if let sameName = existing.first(where: { isSameNamePreset($0, incoming) }) {
            matchedLocalIDs.insert(sameName.id)
            counts.conflicting += 1
        } else {
            counts.added += 1
        }
    }

    private static func isExactPresetMatch(_ lhs: WallpaperPropertyPreset, _ rhs: WallpaperPropertyPreset) -> Bool {
        guard lhs.wallpaperID == rhs.wallpaperID, lhs.name == rhs.name else { return false }
        return lhs.properties == rhs.properties
    }

    private static func isSameNamePreset(_ lhs: WallpaperPropertyPreset, _ rhs: WallpaperPropertyPreset) -> Bool {
        guard lhs.wallpaperID == rhs.wallpaperID else { return false }
        return lhs.name.caseInsensitiveCompare(rhs.name) == .orderedSame
    }

    private static func diffWidgets(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState,
        suggestedDisplayMapping: [String: String]
    ) -> SyncFolderCategoryDiff {
        let targetsByID = Dictionary(localState.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        var counts = DiffAccumulator()
        var matchedLocalIDs = Set<String>()
        for rawIncoming in snapshot.widgets {
            let incoming = previewWidgetForDiff(rawIncoming, mapping: suggestedDisplayMapping, targetsByID: targetsByID)
            classifyWidgetDiff(incoming, existing: localState.widgets, matchedLocalIDs: &matchedLocalIDs, counts: &counts)
        }
        let localOnly = localState.widgets.filter { !matchedLocalIDs.contains($0.id) }.count
        return counts.build(
            category: .widgets,
            incomingCount: snapshot.widgets.count,
            localCount: localState.widgets.count,
            localOnlyCount: localOnly
        )
    }

    private static func previewWidgetForDiff(
        _ raw: DesktopWidget,
        mapping: [String: String],
        targetsByID: [String: SetupPackTargetDisplay]
    ) -> DesktopWidget {
        var incoming = raw
        guard case .display(let sourceID, _) = incoming.placement else { return incoming }
        if let mappedID = mapping[sourceID], let target = targetsByID[mappedID] {
            incoming.placement = PortableSetupCodec.localWidgetPlacement(for: target)
        } else {
            incoming.placement = .main
        }
        return incoming
    }

    private static func classifyWidgetDiff(
        _ incoming: DesktopWidget,
        existing: [DesktopWidget],
        matchedLocalIDs: inout Set<String>,
        counts: inout DiffAccumulator
    ) {
        if let byID = existing.first(where: { $0.id == incoming.id }) {
            matchedLocalIDs.insert(byID.id)
            if widgetContentMatches(byID, incoming) { counts.unchanged += 1 } else { counts.conflicting += 1 }
        } else if let byContent = existing.first(where: { widgetContentMatches($0, incoming) }) {
            matchedLocalIDs.insert(byContent.id)
            counts.unchanged += 1
        } else {
            counts.added += 1
        }
    }

    private static func diffLayouts(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState,
        suggestedDisplayMapping: [String: String]
    ) -> SyncFolderCategoryDiff {
        var counts = DiffAccumulator()
        for incoming in snapshot.layouts {
            classifyLayoutDiff(incoming, existing: localState.layouts, mapping: suggestedDisplayMapping, counts: &counts)
        }
        let localOnly = localState.layouts.filter { !counts.matchedLocalIDs.contains($0.id) }.count
        return counts.build(
            category: .layouts,
            incomingCount: snapshot.layouts.count,
            localCount: localState.layouts.count,
            localOnlyCount: localOnly
        )
    }

    private static func classifyLayoutDiff(
        _ incoming: WallpaperDisplayLayout,
        existing: [WallpaperDisplayLayout],
        mapping: [String: String],
        counts: inout DiffAccumulator
    ) {
        guard let local = matchLayoutForDiff(incoming, in: existing) else {
            counts.added += 1
            return
        }
        counts.matchedLocalIDs.insert(local.id)
        if layoutPairsMatch(incoming: incoming, local: local, mapping: mapping) {
            counts.unchanged += 1
        } else {
            counts.conflicting += 1
        }
    }

    private static func matchLayoutForDiff(
        _ incoming: WallpaperDisplayLayout,
        in existing: [WallpaperDisplayLayout]
    ) -> WallpaperDisplayLayout? {
        if let byID = existing.first(where: { $0.id == incoming.id }) { return byID }
        return existing.first { $0.name.caseInsensitiveCompare(incoming.name) == .orderedSame }
    }

    private static func layoutPairsMatch(
        incoming: WallpaperDisplayLayout,
        local: WallpaperDisplayLayout,
        mapping: [String: String]
    ) -> Bool {
        let remappedPairs = Set(
            incoming.assignments.map { assignment in
                "\(mapping[assignment.displayID] ?? assignment.displayID)=\(assignment.wallpaperID)"
            }
        )
        let localPairs = Set(local.assignments.map { "\($0.displayID)=\($0.wallpaperID)" })
        return remappedPairs == localPairs
    }

    private static func diffVideoTrims(
        snapshot: SyncFolderSnapshot,
        localState: SyncFolderLocalState
    ) -> SyncFolderCategoryDiff {
        var counts = DiffAccumulator()
        for (id, inc) in snapshot.videoTrims {
            guard let loc = localState.videoTrims[id] else {
                counts.added += 1
                continue
            }
            if loc == inc { counts.unchanged += 1 } else { counts.conflicting += 1 }
        }
        let localOnly = Set(localState.videoTrims.keys).subtracting(snapshot.videoTrims.keys).count
        return counts.build(
            category: .videoTrims,
            incomingCount: snapshot.videoTrims.count,
            localCount: localState.videoTrims.count,
            localOnlyCount: localOnly
        )
    }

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
        var collector = PortableWorkshopCollector(validateID: true)
        for item in snapshot.workshopItems {
            collector.register(item.id, title: item.title)
        }
        collector.registerAll(snapshot.favorites)
        collector.registerAll(snapshot.collections.flatMap(\.wallpaperIDs))
        collector.registerAll(snapshot.metadata.keys)
        registerPlaylistWorkshopReferences(snapshot.playlists, into: &collector)
        collector.registerAll(snapshot.presets.map(\.preset.wallpaperID))
        registerWidgetWorkshopReferences(snapshot.widgets, into: &collector)
        collector.registerAll(snapshot.layouts.flatMap(\.assignments).map(\.wallpaperID))
        collector.registerAll(snapshot.videoTrims.keys)
        return collector.items
    }

    private static func registerPlaylistWorkshopReferences(
        _ playlists: [PlaylistPlan],
        into collector: inout PortableWorkshopCollector
    ) {
        for plan in playlists {
            collector.registerAll(plan.playlist.wallpaperIDs)
            if let day = plan.playlist.dayWallpaperID { collector.register(day) }
            if let night = plan.playlist.nightWallpaperID { collector.register(night) }
        }
    }

    private static func registerWidgetWorkshopReferences(
        _ widgets: [DesktopWidget],
        into collector: inout PortableWorkshopCollector
    ) {
        for widget in widgets {
            if case .wallpapers(let ids) = widget.scope {
                collector.registerAll(ids)
            }
        }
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
