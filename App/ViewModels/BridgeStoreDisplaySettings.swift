import Foundation

extension BridgeStore {
    /// A sound edit must not replace a queued wallpaper choice, invalidate a
    /// pending Download and Apply or mark a scheduled change as handled.
    func setAutomationVolume(_ volume: Float, displayID: String) async throws {
        try validateActivationTarget(displayID)
        let target = try displayEditTarget(displayID)
        guard let id = target.wallpaperID else {
            throw AutomationError(message: String(localized: "This display does not have a wallpaper right now."))
        }
        try await commands.run {
            try validateDisplayEditTarget(target)
            try await setDisplayVolumeAsync(
                wallpaperId: id, displayId: displayID, volume: volume, keepingOpenOptions: true)
        }
    }

    /// Apply in the preview is an explicit choice for the captured screen.
    /// The usual activation path commits its edits and assignment together.
    func applyPreviewSelection(_ selection: WallpaperPreviewSession.Selection) async throws {
        let id = selection.wallpaperID
        let display = selection.displayID
        try validateActivationTarget(display, expectedPhysicalID: selection.physicalDisplayID)
        try await finishInspectorDragsBeforeActivation(id, displays: [display])
        let applied = try await commands.run(slot: Self.activationSlot(displayId: display), subject: id) {
            try validateActivationTarget(display, expectedPhysicalID: selection.physicalDisplayID)
            // The person may have moved to another inspector since opening
            // Preview. A no-op should leave that selection and its fields alone.
            if isWallpaperActive(id: id, displayId: display) {
                let options = try await wallpaperOptionsSnapshotAsync(wallpaperId: id)
                try validateActivationTarget(display, expectedPhysicalID: selection.physicalDisplayID)
                if !activationNeedsRefresh, !allHeldWallpaperIDs.contains(id),
                   assignmentIsCurrent(id, on: display, options: options) {
                    onUserWallpaperChoice?(id, display)
                    return
                }
            }
            try await activateWallpaperAsync(id: id, displayId: display, origin: .user)
        }
        // The preview window should never show success for a superseded request.
        guard applied else { throw CancellationError() }
    }

    /// The display and wallpaper a control actually described before it joined
    /// the queue. An unrelated snapshot or another slider step is harmless.
    struct DisplayEditTarget: Hashable {
        let displayID: String
        let physicalID: UInt32?
        let enabled: Bool
        let mode: BridgeDisplayMode
        let mirrorSourceID: String?
        let mirrorPhysicalID: UInt32?
        let wallpaperID: String?
    }

    func displayEditTarget(_ displayID: String, expecting wallpaperID: String? = nil) throws -> DisplayEditTarget {
        guard let row = settingsSnapshot.displays.first(where: { $0.displayId == displayID }) else {
            throw InvalidControlValue()
        }
        guard isAttachedPlaybackTarget(displayID, title: row.title) else {
            throw WallpaperDisplayLayoutError.changed
        }
        let monitor = monitorInformationSnapshot.rows.first { $0.displayId == displayID }
        let source = row.selectedMirrorTarget
        // A disabled source can stay selected while absent from the choices.
        // The row then has no active source to pin and must still allow the
        // user to choose a replacement or return to independent playback.
        let sourcePhysicalID = source.flatMap { row.mirrorTargets.contains($0) ? physicalDisplayID($0) : nil }
        let shown = monitor.flatMap { $0.wallpaperId.isEmpty ? nil : $0.wallpaperId }
        if let wallpaperID, !row.isIndependent || shown != wallpaperID {
            throw WallpaperActionError(message: L("This display now shows another wallpaper."))
        }
        return DisplayEditTarget(
            displayID: displayID, physicalID: physicalDisplayID(displayID), enabled: row.enabled,
            mode: row.mode, mirrorSourceID: source, mirrorPhysicalID: sourcePhysicalID,
            wallpaperID: shown)
    }

    @discardableResult
    func validateDisplayEditTarget(_ target: DisplayEditTarget) throws -> BridgeDisplaySettingsRow {
        try Task.checkCancellation()
        guard let row = settingsSnapshot.displays.first(where: { $0.displayId == target.displayID }),
              try displayEditTarget(target.displayID) == target else {
            throw WallpaperActionError(message: L("The display or its wallpaper changed. Check the display and try again."))
        }
        return row
    }
}
