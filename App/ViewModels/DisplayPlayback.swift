import Foundation

/// The presentation decisions that affect the display summaries. Only a
/// changed reading invalidates them; inspecting status does not run a rule.
struct DisplayPresentation: Equatable {
    var global = GlobalPresentation.running
    var suspended = Set<UInt32>()
    var idle = Set<UInt32>()
    var resuming = Set<UInt32>()
    var failed = Set<UInt32>()
    var resumingAll = false
    var failedGlobally = false
    var presenting = false
    var unattended = false
    var screenTime = false
    var otherAudio = false
    var condition: EngagedSystemCondition?
    var focus: AppRuleAction?
}

/// One display's actual presentation state. A selection, an assignment and
/// evidence of a ready surface are deliberately independent.
struct DisplayPlayback: Equatable, Sendable {
    enum Phase: String, Sendable {
        case unavailable, disconnected, disabled, mirroring, switching, empty
        case missing, held, failed, paused, suspended, starting, playing, displayed
    }

    enum Recovery: Equatable, Sendable {
        case displays, playback, refresh, release, retryWeb, retryScene
    }

    let displayID: String
    let physicalDisplayID: UInt32?
    let wallpaperID: String?
    let isSelectable: Bool
    let isMissing: Bool
    let phase: Phase
    let status: String
    let detail: String?
    let recovery: Recovery?
    let startupRevision: UInt64?

    var isPlaying: Bool { phase == .playing }

    /// A different display may still need the global transport. An assignment
    /// with no playable surface on any display must not enable that control.
    var allowsPlaybackControl: Bool {
        guard isSelectable, wallpaperID != nil else { return false }
        switch phase {
        case .missing, .failed, .held, .disabled, .mirroring, .disconnected, .empty: return false
        case .unavailable, .switching, .starting, .playing, .paused, .suspended, .displayed: return true
        }
    }

    var symbol: String {
        switch phase {
        case .unavailable, .disconnected: "exclamationmark.triangle"
        case .disabled: "power"
        case .mirroring: "rectangle.on.rectangle"
        case .switching, .starting: "arrow.triangle.2.circlepath"
        case .empty: "display"
        case .missing, .failed: "exclamationmark.triangle"
        case .held: "shield"
        case .paused, .suspended: "pause.circle"
        case .playing: "play.circle"
        case .displayed: "photo"
        }
    }

    @MainActor var recoveryTitle: String? {
        switch recovery {
        case .displays: SettingsSection.displays.openTitle
        case .playback: SettingsSection.playback.openTitle
        case .refresh: L("Refresh Library")
        case .release: L("Try again")
        case .retryWeb, .retryScene: L("Retry")
        case nil: nil
        }
    }
}

extension BridgeStore {
    func hasControllablePlayback(including current: DisplayPlayback? = nil) -> Bool {
        if current?.allowsPlaybackControl == true { return true }
        return settingsSnapshot.displays.contains { display in
            display.isIndependent && display.displayId != current?.displayID &&
                displayPlayback(for: display.displayId).allowsPlaybackControl
        }
    }

    /// Both the menu bar and Now Playing can outlive a failed surface. Compare
    /// the display, assignment and startup revision again when the action runs.
    func recoverDisplayPlayback(_ state: DisplayPlayback) async throws {
        guard displayPlayback(for: state.displayID) == state else { throw WallpaperDisplayLayoutError.changed }
        switch state.recovery {
        case .refresh:
            try await commands.run {
                guard self.displayPlayback(for: state.displayID) == state else {
                    throw WallpaperDisplayLayoutError.changed
                }
                try await self.refreshAllAsync()
                try await self.refreshLibraryAsync()
            }
        case .release:
            try await commands.run(subject: state.wallpaperID) {
                guard let id = state.wallpaperID, self.displayPlayback(for: state.displayID) == state,
                      self.heldWallpaperIDs.contains(id) else { throw WallpaperDisplayLayoutError.changed }
                try await self.releaseHeldWallpaperAsync(id: id)
            }
        case .retryWeb:
            guard let id = state.wallpaperID, let display = state.physicalDisplayID,
                  let retryHostWallpaper else { throw WallpaperDisplayLayoutError.changed }
            retryHostWallpaper(id, display)
        case .retryScene:
            try await retryStoppedSceneAsync(displayId: state.displayID)
        case .playback, .displays, nil:
            // The caller handles navigation to Settings without changing playback.
            throw WallpaperDisplayLayoutError.changed
        }
    }

    func observePlaybackPolicy(
        _ policy: WallpaperPresentationPolicy,
        presentationActive: @escaping @MainActor () -> Bool = { false },
        connected: @escaping @MainActor () -> Set<UInt32> = { Set(SystemDisplays.screens().map(\.id)) }
    ) {
        observedPlaybackPolicy?.onPlaybackChange = nil
        observedPlaybackPolicy?.onScreenLayoutChange = nil
        observedPlaybackPolicy = policy
        self.presentationActive = presentationActive
        connectedPlaybackDisplays = connected
        policy.onPlaybackChange = { [weak self] in self?.refreshDisplayPlayback() }
        policy.onScreenLayoutChange = { [weak self] in self?.refreshPlaybackDisplays() }
        refreshPlaybackDisplays()
        refreshDisplayPlayback()
    }

    /// Read the physical list once per screen change. Rendering a row and
    /// opening a popover only inspect this snapshot.
    func refreshPlaybackDisplays() {
        let connected = connectedPlaybackDisplays?()
        if connected != attachedPlaybackDisplayIDs { attachedPlaybackDisplayIDs = connected }
    }

    func isAttachedPlaybackTarget(_ displayID: String, title: String) -> Bool {
        guard let attached = attachedPlaybackDisplayIDs else { return true }
        guard let id = ResolvedDisplayTitles.liveDisplayID(displayID, title: title) else { return false }
        return attached.contains(id)
    }

    func refreshDisplayPlayback() {
        guard let policy = observedPlaybackPolicy else { return }
        let state = DisplayPresentation(
            global: policy.globalPresentation,
            suspended: policy.suspendedDisplayIDs, idle: policy.idleDisplayIDs,
            resuming: policy.resumingDisplayIDs, failed: policy.failedDisplayDeliveries,
            resumingAll: policy.resumingGlobally, failedGlobally: policy.failedPlaybackDelivery,
            presenting: presentationActive(), unattended: policy.isUnattended,
            screenTime: policy.withdrawnForScreenTime, otherAudio: policy.pausedForAudio,
            condition: SystemConditionState.shared.engaged.strongestRuleAction,
            focus: policy.isSuspended ? FocusFilterState.shared.action : nil)
        if state != displayPresentation { displayPresentation = state }
    }

    func displayPlayback(for displayID: String, titles: ResolvedDisplayTitles? = nil) -> DisplayPlayback {
        let row = settingsSnapshot.displays.first { $0.displayId == displayID }
        let physical = row.flatMap { ResolvedDisplayTitles.liveDisplayID(displayID, title: $0.title) }
        let monitor = monitorInformationSnapshot.rows.first { $0.displayId == displayID }
        let id = monitor.flatMap { $0.wallpaperId.isEmpty ? nil : $0.wallpaperId }
        let entry = id.flatMap { id in librarySnapshot.wallpapers.first { $0.id == id } }
        let missing = id != nil && entry == nil && libraryLoadState == .loaded
        let connected = row.map { isAttachedPlaybackTarget(displayID, title: $0.title) } ?? false
        let host = physical.flatMap { physical in
            hostWallpaperStates.values.first {
                $0.displayID == physical && $0.wallpaperID == id && $0.phase != .closed
            }
        }
        var mirrorStatus: String?
        func state(_ phase: DisplayPlayback.Phase, _ status: String, _ detail: String? = nil,
                   _ recovery: DisplayPlayback.Recovery? = nil) -> DisplayPlayback {
            // A mirror has its own surface and coverage. Keep the source visible and
            // describe a local problem without offering to restart the source.
            let description: String?
            if mirrorStatus != nil, phase != .playing, phase != .displayed {
                description = detail.map { "\(status) · \($0)" } ?? status
            } else {
                description = detail
            }
            return DisplayPlayback(displayID: displayID, physicalDisplayID: physical, wallpaperID: id,
                                   isSelectable: row?.isIndependent == true && connected,
                                   isMissing: missing, phase: mirrorStatus == nil ? phase : .mirroring,
                                   status: mirrorStatus ?? status, detail: description,
                                   recovery: mirrorStatus == nil ? recovery : .displays,
                                   startupRevision: host?.startupRevision)
        }
        if row == nil, libraryLoadState == .loading { return state(.unavailable, L("Starting…")) }
        guard let row, connected else { return state(.disconnected, L("Display disconnected"), nil, .displays) }
        guard row.enabled else { return state(.disabled, L("Wallpaper off"), nil, .displays) }
        var owner = displayID
        if row.mode == .mirror {
            let source = row.selectedMirrorTarget.flatMap { target in
                settingsSnapshot.displays.first { $0.displayId == target }
            }
            guard let source, source.isIndependent,
                  isAttachedPlaybackTarget(source.displayId, title: source.title) else {
                return state(.mirroring, L("Mirror source unavailable"), nil, .displays)
            }
            let resolved = titles?.title(source.title, displayId: source.displayId) ?? source.title
            let short = TargetDisplayOption.name(of: resolved)
            let duplicate = settingsSnapshot.displays.contains { other in
                guard other.displayId != source.displayId else { return false }
                let label = titles?.title(other.title, displayId: other.displayId) ?? other.title
                return TargetDisplayOption.name(of: label) == short
            }
            let title = duplicate ? resolved : short
            mirrorStatus = L("Mirrors \(title)")
            owner = source.displayId
        }
        if commands.isActive(slot: Self.activationSlot(displayId: owner)) {
            return state(.switching, L("Changing wallpaper…"))
        }
        guard let id else { return state(.empty, L("No wallpaper selected")) }
        if LibraryDriveStatus.shared.disconnectedRoot != nil {
            return state(.unavailable, L("Library drive disconnected"),
                         L("The wallpaper library’s drive is disconnected. Wallpapers are stopped."))
        }
        if allHeldWallpaperIDs.contains(id) {
            return state(.held, L("Held after repeated crashes"), nil, entry != nil ? .release : .refresh)
        }
        if activationNeedsRefresh || libraryLoadState == .loading {
            return state(.unavailable, L("Checking wallpaper…"), nil, activationNeedsRefresh ? .refresh : nil)
        }
        let mode = settingsSnapshot.sceneUpdateModes.first { $0.displayId == physical && $0.wallpaperId == id }
        let scene = settingsSnapshot.sceneRenderers.first { $0.displayId == physical && $0.wallpaperId == id }
        // The renderer can have both a Metal backend and a continuous clock
        // while it is still waiting for the first frame.
        let readyScene = mode?.reasons.contains("no_frame_yet") != true &&
            (scene?.backend == "native_metal" || mode?.mode == "continuous"
                || mode?.mode == "waiting_for_event" || mode?.mode == "waiting_for_deadline")
        let ready = readyScene || host?.phase == .ready
        if missing && !ready {
            return state(.missing, L("Wallpaper unavailable"), L("This wallpaper is no longer installed. Refresh your library."), .refresh)
        }
        let sourceNote = missing ? L("The source is missing. This wallpaper is still loaded.") : nil
        if manualPlaybackPaused { return state(.paused, L("All wallpapers paused"), sourceNote) }
        if appSnapshot.autoPausedForBattery {
            return state(.suspended, L("Paused on battery"), sourceNote, .playback)
        }
        let policy = displayPresentation
        if policy.failedGlobally || physical.map(policy.failed.contains) == true {
            return state(.unavailable, L("Playback status unavailable"), nil, .refresh)
        }
        if policy.presenting { return state(.suspended, L("Paused for presentation"), sourceNote) }
        if policy.global != .running {
            let stopped = policy.global == .unloaded
            if let condition = policy.condition, !stopped || condition.effect == .stop {
                return state(.suspended, condition.statusText, sourceNote, .playback)
            }
            if policy.focus == (stopped ? .stop : .pause) {
                return state(.suspended, stopped ? L("Stopped by Focus") : L("Paused by Focus"), sourceNote, .playback)
            }
            if !stopped && policy.otherAudio {
                return state(.suspended, L("Paused while another app plays audio"), sourceNote, .playback)
            }
            if policy.screenTime { return state(.suspended, L("Hidden for Screen Time"), nil, .playback) }
            return state(.suspended, stopped ? L("Stopped by a playback rule") : L("Paused by a playback rule"),
                         sourceNote, policy.unattended ? nil : .playback)
        }
        if let physical, policy.suspended.contains(physical) {
            return state(.suspended, policy.idle.contains(physical)
                ? L("Paused while another display is in use") : L("Paused while covered"), sourceNote, .playback)
        }
        if policy.resumingAll || physical.map(policy.resuming.contains) == true {
            return state(.starting, L("Resuming…"))
        }
        if let host, host.phase == .failed {
            return state(.failed, L("Wallpaper failed to start"), host.message,
                         host.kind == .web && host.canRetry && retryHostWallpaper != nil ? .retryWeb : nil)
        }
        if mode?.mode == "stopped_after_failure" || scene?.failureStage != nil {
            return state(.failed, L("Scene stopped after an error"), scene?.failureReason,
                         mode?.mode == "stopped_after_failure" ? .retryScene : nil)
        }
        guard ready else {
            if case .failed(let error) = libraryLoadState {
                return state(.unavailable, L("Wallpaper unavailable"), error, .refresh)
            }
            if entry?.supported == false { return state(.unavailable, L("This wallpaper cannot be rendered on this Mac.")) }
            return state(.starting, L("Starting…"))
        }
        if InspectorPolicy.isPackagedStill(id) {
            return state(.displayed, L("Image displayed"), sourceNote, missing ? .refresh : nil)
        }
        return state(.playing, L("Playing"), sourceNote ?? host?.message, missing ? .refresh : nil)
    }
}
