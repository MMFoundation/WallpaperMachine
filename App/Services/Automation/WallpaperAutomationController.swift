import Foundation

/// Connects automatic selection to existing transactional wallpaper and playlist commands.
@MainActor
final class WallpaperAutomationController {
    let scheduler: WallpaperAutomationScheduler

    init(bridge: BridgeStore, rules: WallpaperAutomationStore, playlists: PlaylistStore, collections: WallpaperCollectionStore,
         focus: FocusFilterState, displays: @escaping @MainActor () -> [String],
         targetDisplay: @escaping @MainActor () -> String, canRun: @escaping @MainActor (String) -> Bool,
         playlistScheduler: PlaylistScheduler, spaceMonitor: WallpaperSpaceMonitor? = nil,
         onBattery: (@MainActor () -> Bool)? = nil,
         appWallpaperSwitch: (@MainActor (String) -> AppWallpaperSwitch?)? = nil,
         isPresentationMode: @escaping @MainActor () -> Bool = { false },
         onInputsChanged: @escaping @MainActor (Notification.Name) -> Void,
         onSettled: @escaping @MainActor () -> Void) {
        scheduler = WallpaperAutomationScheduler(store: rules, focus: focus,
            displays: displays, targetDisplay: targetDisplay, canRun: canRun,
            capture: { display in
                .init(playlist: playlists.playlist(for: display), wallpaperID: bridge.shownWallpaperID(on: display),
                      wasUserPaused: playlists.holds[display] == .userPaused ? true : nil)
            }, queue: { display, operation in
                let physical = bridge.physicalDisplayID(display)
                return try await bridge.commands.runReporting(
                    slot: BridgeStore.activationSlot(displayId: display), origin: .automation) {
                        try Task.checkCancellation()
                        try bridge.validateActivationTarget(display, expectedPhysicalID: physical)
                        try await operation()
                    }
            }, apply: { target, display in
                try await Self.apply(target, to: display, bridge: bridge, playlists: playlists, collections: collections)
            }, restore: { state, display, preserveWallpaper in
                if !preserveWallpaper {
                    if let id = state.wallpaperID {
                        // An offline project can return. Keep its journal until a retry succeeds,
                        // the user chooses something else or explicit deletion prunes the id.
                        try Self.requireAvailable(id, on: display, bridge: bridge)
                        try await bridge.activateWallpaperAsync(id: id, displayId: display, origin: .automation)
                    } else if bridge.shownWallpaperID(on: display) != nil {
                        try await bridge.assignSavedWallpaperAsync(id: nil, displayId: display, origin: .automation)
                    }
                }
                // The playlist can be edited or deleted while the wallpaper starts.
                let baseline = rules.focusRestore[display]?.before ?? state
                var restored = baseline.playlist
                // Keep temporarily missing IDs. The scheduler filters eligibility on each
                // pick and explicit removals already prune the recovery record.
                if let id = restored.planID, playlists.plan(id: id) == nil { restored.planID = nil }
                if restored.source == .collection, restored.collectionID.flatMap({ collections.collection(id: $0) }) == nil {
                    restored.source = .list
                    restored.collectionID = nil
                    restored.wallpaperIDs = []
                }
                playlists.restore(restored, on: display, userPaused: baseline.wasUserPaused == true)
                if baseline.wasUserPaused != true { playlistScheduler.holdCurrentPeriod(display) }
            }, spaceMonitor: spaceMonitor, spaceVisit: { display in
                guard bridge.lockScreenWallpaper?.isRequested != true, bridge.lockScreenWallpaper?.ownsDesktopProvider != true,
                      let row = bridge.settingsSnapshot.displays.first(where: { $0.displayId == display }),
                      let physical = spaceMonitor?.physicalDisplay(display, title: row.title) else { return nil }
                return spaceMonitor?.visit(for: physical)
            }, isPresentationPaused: {
                bridge.appSnapshot.playbackState == .paused || isPresentationMode()
            }, onBattery: onBattery ?? {
                bridge.settingsSnapshot.onBatteryPower
            }, appWallpaperSwitch: appWallpaperSwitch ?? { _ in nil })
        scheduler.onSettled = { [weak playlistScheduler] in playlistScheduler?.evaluate(); onSettled() }
        scheduler.onInputsChanged = onInputsChanged
        rules.manualChoice = { [weak scheduler = self.scheduler] display in scheduler?.noteManualChoice(display) }
    }

    private static func requireAvailable(_ id: String, on display: String, bridge: BridgeStore) throws {
        guard bridge.librarySnapshot.wallpapers.contains(where: { $0.id == id && $0.supported }),
              !bridge.allHeldWallpaperIDs.contains(id) || bridge.shownWallpaperID(on: display) == id else {
            throw AutomationError(message: String(localized: "The wallpaper chosen by this rule is no longer available."))
        }
    }

    private static func apply(_ target: WallpaperAutomationTarget, to display: String,
                              bridge: BridgeStore, playlists: PlaylistStore, collections: WallpaperCollectionStore) async throws {
        try Task.checkCancellation()
        guard bridge.settingsSnapshot.displays.contains(where: { $0.displayId == display && $0.isIndependent }) else {
            throw AutomationError(message: String(localized: "The automatic wallpaper target display is unavailable."))
        }
        switch target.kind {
        case .wallpaper:
            try requireAvailable(target.id, on: display, bridge: bridge)
            try await bridge.activateWallpaperAsync(id: target.id, displayId: display, origin: .automation)
            playlists.stop(display)
        case .playlist:
            try applyPlaylist(target.id, to: display, playlists: playlists, collections: collections)
        }
    }

    static func applyPlaylist(_ id: String, to display: String, playlists: PlaylistStore,
                              collections: WallpaperCollectionStore) throws {
        guard let plan = playlists.plan(id: id) else { throw LibraryOrganizationError.missingPlan }
        if plan.playlist.source == .collection,
           plan.playlist.collectionID.flatMap({ collections.collection(id: $0) }) == nil {
            throw LibraryOrganizationError.missingCollection
        }
        try playlists.applyPlan(id, to: display)
    }
}
