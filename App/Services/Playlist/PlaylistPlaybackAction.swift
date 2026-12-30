import Foundation

/// User commands shared by the menu bar and Control Panel. A saved plan takes the same
/// activation slot as a wallpaper switch. Pause, Resume and Stop keep their own turn in the queue.
enum PlaylistPlaybackAction: Equatable, Sendable {
    case apply(plan: String)
    case pause, resume, stop

    @MainActor
    func perform(on display: String, bridge: BridgeStore, playlists: PlaylistStore,
                 collections: WallpaperCollectionStore, automations: WallpaperAutomationStore) async throws {
        switch self {
        case .apply(let id):
            try await queue(on: display, slot: BridgeStore.activationSlot(displayId: display),
                            bridge: bridge, automations: automations) {
                try WallpaperAutomationController.applyPlaylist(id, to: display, playlists: playlists, collections: collections)
            }
        case .pause, .resume:
            try await queue(on: display, bridge: bridge) {
                let previousHold = playlists.holds[display]
                if self == .pause {
                    guard playlists.playlist(for: display).mode != .off else { return }
                    playlists.setHold(.userPaused, on: display)
                } else {
                    playlists.resumeHandler?(display)
                }
                if previousHold != playlists.holds[display] {
                    try automations.updateTemporaryPlanPause(on: display, playlist: playlists.playlist(for: display),
                                                              paused: playlists.holds[display] == .userPaused)
                }
            }
        case .stop:
            try await queue(on: display, bridge: bridge, automations: automations) {
                playlists.stop(display)
            }
        }
    }

    @MainActor
    private func validate(display: String, bridge: BridgeStore) throws {
        guard bridge.settingsSnapshot.displays.contains(where: {
            $0.displayId == display && $0.isIndependent && bridge.isAttachedPlaybackTarget(display, title: $0.title)
        }) else {
            throw InvalidControlValue()
        }
    }

    @MainActor
    private func queue(on display: String, slot: String? = nil, bridge: BridgeStore,
                       automations: WallpaperAutomationStore? = nil,
                       _ operation: () throws -> Void) async throws {
        try validate(display: display, bridge: bridge)
        let physical = bridge.physicalDisplayID(display)
        try await bridge.commands.run(slot: slot) {
            try validate(display: display, bridge: bridge)
            try bridge.validateActivationTarget(display, expectedPhysicalID: physical)
            try operation()
            automations?.manualChoice?(display)
        }
    }
}
