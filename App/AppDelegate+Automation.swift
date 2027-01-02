import AppKit

/// Commands from Shortcuts, links, hot keys and menus share the same display
/// validation, per-display command queue and status reporting.
extension AppDelegate {
    func canActivateNextWallpaper(store: BridgeStore, displayId: String) -> Bool {
        if PlaylistStore.shared.playlist(for: displayId).mode == .rotate {
            return playlistScheduler?.canSkip(displayId) ?? false
        }
        return store.nextWallpaperID(displayId: displayId) != nil
    }

    /// Runs a command from a link, a keyboard shortcut or the menu bar. A failure shows in the
    /// menu bar menu, as one from the menu itself does, and in an alert too when `alertsOnFailure`.
    func runAutomation(_ command: AutomationCommand, alertsOnFailure: Bool = false) {
        Task {
            do {
                try await AppAutomation.shared.perform(command)
                lastError = nil
            } catch {
                lastError = error
                AppLog.warn("\(String(describing: command)) failed: \(error.localizedDescription)")
                if alertsOnFailure { presentErrorAlert(error) }
            }
            rebuildMenu()
        }
    }

    /// Carries out a command from outside the window: the Shortcuts app, a link, a keyboard
    /// shortcut or the menu bar. Switches share the panel's per-display slot, so the latest
    /// request for a display wins.
    func performAutomation(_ command: AutomationCommand) async throws {
        guard let store, !shutdownInProgress, !shutdownComplete else { throw AutomationError.notReady }
        switch command {
        case .play, .pause, .togglePlayback:
            try await runPlayback(command, store: store)
        case .mute, .unmute, .toggleMute:
            changeMute(command)
        case .previous, .next, .random, .apply, .applyEverywhere, .removeWallpaper:
            try await switchWallpaper(command, store: store)
        case .applyPlaylist, .applyPreset, .applyDisplayLayout, .toggleFavorite, .setVolume:
            try await changeWallpaperSettings(command, store: store)
        case .toggleDesktopWidgets, .toggleDesktopIcons, .togglePresentationMode, .showCarousel, .open:
            try await performDesktopCommand(command, store: store)
        }
    }

    private func switchWallpaper(_ command: AutomationCommand, store: BridgeStore) async throws {
        switch command {
        case .previous(let display):
            try await activatePrevious(on: display, store: store)
        case .next(let display):
            try await activateNext(on: display, store: store)
        case .random(let display, let pool, let collectionQuery):
            try await activateRandom(on: display, pool: pool, collectionQuery: collectionQuery, store: store)
        case .apply(let id, let display):
            try await applyWallpaper(id, on: display, store: store)
        case .applyEverywhere(let id):
            try await applyEverywhere(id, store: store)
        case .removeWallpaper(let display):
            // Takes the display's turn in the queue, and leaves its playlist waiting.
            try await store.removeShownWallpaperAsync(displayId: try automationDisplay(display, store: store))
        default:
            throw InvalidControlValue()
        }
    }

    private func changeWallpaperSettings(_ command: AutomationCommand, store: BridgeStore) async throws {
        switch command {
        case .applyPlaylist(let id, let display):
            try await applyPlaylist(id, on: display, store: store)
        case .applyPreset(let id):
            try await applyPreset(id, store: store)
        case .applyDisplayLayout(let id):
            let layout = try WallpaperDisplayLayoutStore.shared.layout(id)
            try await store.applyDisplayTransferAsync(.layout(layout.assignments))
        case .toggleFavorite(let wallpaperID, let display):
            try toggleFavorite(wallpaperID, on: display, store: store)
        case .setVolume(let volume, let displayID):
            try await setVolume(volume, on: displayID, store: store)
        default:
            throw InvalidControlValue()
        }
    }

    private func performDesktopCommand(_ command: AutomationCommand, store: BridgeStore) async throws {
        switch command {
        case .toggleDesktopWidgets:
            setDesktopWidgetsHidden(!desktopWidgetsHidden)
            publishAutomationStatus()
        case .toggleDesktopIcons:
            let icons = FinderDesktopIcons()
            try icons.setShown(!icons.areShown)
        case .togglePresentationMode:
            guard let presentationMode else { throw AutomationError.notReady }
            try await presentationMode.toggle()
        case .showCarousel(let display):
            try toggleWallpaperCarousel(on: display, store: store)
        case .open(let page):
            showControlPanel(page: page)
        default:
            throw InvalidControlValue()
        }
    }

    private func runPlayback(_ command: AutomationCommand, store: BridgeStore) async throws {
        do {
            try await store.commands.run {
                try await AppAutomation.performPlayback(command, store: store)
            }
        } catch {
            // What playback is in is not known until the next snapshot.
            playbackSnapshotCurrent = false
            throw error
        }
        playbackSnapshotCurrent = true
    }

    private func changeMute(_ command: AutomationCommand) {
        // A preference, not a renderer command: the presentation policy hears the change and
        // delivers it through its own serialized audio path, so this needs no queue turn.
        let preferences = PlaybackPreferences.shared
        let muted = command == .mute || (command == .toggleMute && !preferences.wallpapersMuted)
        guard muted != preferences.wallpapersMuted else { return }
        preferences.wallpapersMuted = muted
        AppLog.info("all wallpapers \(muted ? "muted" : "unmuted")")
    }

    /// Capture the physical screen before queuing. A display may be disabled or
    /// the same settings row assigned to another screen while this request waits.
    private func runActivation(
        on displayID: String, store: BridgeStore, subject: String? = nil,
        _ operation: @MainActor () async throws -> Void
    ) async throws {
        let physical = store.physicalDisplayID(displayID)
        if let subject { try requireInstalled(subject, store: store) }
        try await store.commands.run(slot: BridgeStore.activationSlot(displayId: displayID), subject: subject) {
            _ = try self.automationDisplay(displayID, store: store)
            try store.validateActivationTarget(displayID, expectedPhysicalID: physical)
            try await operation()
        }
    }

    private func activatePrevious(on display: String?, store: BridgeStore) async throws {
        let displayId = try automationDisplay(display, store: store)
        try await runActivation(on: displayId, store: store) {
            try await store.activatePreviousWallpaperAsync(displayId: displayId)
        }
    }

    private func activateNext(on display: String?, store: BridgeStore) async throws {
        let displayId = try automationDisplay(display, store: store)
        // The playlist's own next, with a fresh interval after it; a switch it is already
        // making counts as the answer rather than falling back to the library order.
        if PlaylistStore.shared.playlist(for: displayId).mode == .rotate {
            guard PlaylistStore.shared.skipHandler?(displayId) == true else {
                throw AutomationError(
                    message: String(localized: "This display’s playlist has no other wallpaper to change to."))
            }
            return
        }
        // "Next" is measured from whatever the display shows when this one gets its turn.
        try await runActivation(on: displayId, store: store) {
            guard let id = store.nextWallpaperID(displayId: displayId) else {
                throw AutomationError(message: String(localized: "There is no other wallpaper to change to."))
            }
            try await store.activateWallpaperAsync(id: id, displayId: displayId, origin: .user)
        }
    }

    private func activateRandom(
        on display: String?, pool: AutomationCommand.RandomPool, collectionQuery: String?, store: BridgeStore
    ) async throws {
        let displayId = try automationDisplay(display, store: store)
        let resolvedCollection: WallpaperCollection?
        if let collectionQuery {
            guard let found = WallpaperCollectionStore.shared.collection(matching: collectionQuery) else {
                throw AutomationError(message: String(localized: "No collection named “\(collectionQuery)” was found."))
            }
            resolvedCollection = found
        } else {
            resolvedCollection = nil
        }
        // The pick is made when the display's turn comes; see `activateRandomWallpaperAsync`.
        try await store.activateRandomWallpaperAsync(
            displayId: displayId, pool: pool,
            favorites: PanelPreferences.favorites(), playlists: .shared,
            collectionID: resolvedCollection?.id,
            collectionWallpaperIDs: resolvedCollection?.wallpaperIDs)
    }

    private func requireInstalled(_ id: String, store: BridgeStore) throws {
        guard store.librarySnapshot.wallpapers.contains(where: { $0.id == id }) else {
            throw AutomationError(message: String(localized: "No installed wallpaper has the id “\(id)”."))
        }
    }

    private func applyWallpaper(_ id: String, on display: String?, store: BridgeStore) async throws {
        let displayId = try automationDisplay(display, store: store)
        try await runActivation(on: displayId, store: store, subject: id) {
            try await store.activateWallpaperAsync(id: id, displayId: displayId, origin: .user)
        }
    }

    private func applyEverywhere(_ id: String, store: BridgeStore) async throws {
        try requireInstalled(id, store: store)
        // One command for the whole operation, which takes its own turn in the queue.
        try await store.activateWallpaperEverywhereAsync(id: id)
    }

    private func applyPlaylist(_ id: String, on display: String?, store: BridgeStore) async throws {
        let displayID = try automationDisplay(display, store: store)
        try await runActivation(on: displayID, store: store) {
            try WallpaperAutomationController.applyPlaylist(id, to: displayID, playlists: .shared, collections: .shared)
            WallpaperAutomationStore.shared.manualChoice?(displayID)
        }
    }

    private func applyPreset(_ id: String, store: BridgeStore) async throws {
        let presets = WallpaperPresetStore.shared
        let preset = try presets.preset(id: id)
        guard store.librarySnapshot.wallpapers.contains(where: { $0.id == preset.wallpaperID && $0.supported }) else {
            throw AutomationError(message: String(localized: "This preset’s wallpaper is no longer installed."))
        }
        try await store.commands.run(slot: "preset:\(preset.wallpaperID)", subject: preset.wallpaperID) {
            let current = try presets.preset(id: id)
            let options = try await store.wallpaperOptionsSnapshotAsync(wallpaperId: current.wallpaperID)
            try await presets.apply(current, options: options, bridge: store, userInitiated: true)
        }
    }

    private func favoriteTarget(_ wallpaperID: String?, on display: String?, store: BridgeStore) throws -> String {
        if let wallpaperID {
            try requireInstalled(wallpaperID, store: store)
            return wallpaperID
        }
        let displayId = try automationDisplay(display, store: store)
        guard let shown = store.shownWallpaperID(on: displayId) else {
            throw AutomationError(message: String(localized: "This display does not have a wallpaper right now."))
        }
        return shown
    }

    private func toggleFavorite(_ wallpaperID: String?, on display: String?, store: BridgeStore) throws {
        let targetID = try favoriteTarget(wallpaperID, on: display, store: store)
        try PanelPreferences.toggleFavorite(targetID, in: ClientPreferences.defaults)
        publishAutomationStatus()
    }

    private func setVolume(_ volume: Float, on displayID: String?, store: BridgeStore) async throws {
        guard volume.isFinite, (0...1).contains(volume) else {
            throw AutomationError(message: String(localized: "Volume must be between 0% and 100%."))
        }
        let resolvedDisplay = try automationDisplay(displayID, store: store)
        try await store.setAutomationVolume(volume, displayID: resolvedDisplay)
    }

    /// Brings up the control panel on `page`, or where it was when none is named.
    private func showControlPanel(page: AutomationCommand.Page?) {
        switch page {
        case .discover?:
            showDiscover()
        case .pixiv?:
            pixivStore.loadIfNeeded()
            showControlPanel(selection: .pixiv)
        case .settings?:
            showControlPanel(selection: .settings)
        case .installed?:
            showControlPanel(selection: .wallpaper)
        case nil:
            showControlPanel(selection: controlPanelNavigation.selection ?? .wallpaper)
        }
    }

    /// Opens the wallpaper carousel, or closes it: the shortcut that opened it closes it again,
    /// like the menu bar icon and its panel.
    private func toggleWallpaperCarousel(on display: String?, store: BridgeStore) throws {
        if wallpaperCarousel.isShown { return wallpaperCarousel.close() }
        try showWallpaperCarousel(on: try carouselDisplay(display, store: store), store: store)
    }

    static func availableAutomationDisplays(store: BridgeStore) -> [BridgeDisplaySettingsRow] {
        StatusMenuModel.eligibleDisplays(store.settingsSnapshot.displays,
                                         connected: Set(SystemDisplays.screens().map(\.id)))
    }

    /// The display a command names, or the panel's target display; only an enabled display
    /// that shows its own wallpaper can be switched.
    private func automationDisplay(_ requested: String?, store: BridgeStore) throws -> String {
        let id = requested ?? controlPanelNavigation.targetDisplayID
        guard Self.availableAutomationDisplays(store: store).contains(where: { $0.displayId == id }) else {
            throw AutomationError(message: String(localized: "No enabled display showing its own wallpaper has the id “\(id)”."))
        }
        return id
    }

    /// The display the wallpaper carousel opens over: the one named, or else the one under the
    /// pointer when it can be switched, so the row appears where the user is looking, or else the
    /// panel's target display, which the other shortcuts act on.
    private func carouselDisplay(_ requested: String?, store: BridgeStore) throws -> String {
        if let requested { return try automationDisplay(requested, store: store) }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
        let eligible = Self.availableAutomationDisplays(store: store).map {
            (id: $0.displayId, physicalID: ResolvedDisplayTitles.liveDisplayID($0.displayId, title: $0.title))
        }
        let chosen = WallpaperCarouselModel.display(
            underPointer: screen.flatMap(SystemDisplays.id(of:)), eligible: eligible,
            target: controlPanelNavigation.targetDisplayID)
        return try automationDisplay(chosen, store: store)
    }

    func setDesktopWidgetsHidden(_ hidden: Bool) {
        guard desktopWidgetsHidden != hidden else { return }
        desktopWidgetsHidden = hidden
        if hidden {
            desktopWidgets?.stop()
        } else {
            desktopWidgets?.start()
        }
        AppLog.info("desktop widgets \(hidden ? "hidden" : "shown")")
    }

    func currentAutomationWallpaperStatus(
        display requested: String?,
        store: BridgeStore
    ) async throws -> AppAutomation.CurrentWallpaperStatus {
        let available = Self.availableAutomationDisplays(store: store)
        let resolvedID: String
        if let requested {
            resolvedID = try automationDisplay(requested, store: store)
        } else if available.contains(where: { $0.displayId == controlPanelNavigation.targetDisplayID }) {
            resolvedID = controlPanelNavigation.targetDisplayID
        } else if let primary = available.first(where: { $0.displayId == "primary" }) ?? available.first {
            resolvedID = primary.displayId
        } else {
            resolvedID = try automationDisplay(nil, store: store)
        }
        let muted = try await AppAutomation.isMuted(on: resolvedID, store: store) {
            PlaybackPreferences.shared.wallpapersMuted || self.presentationPolicy?.isAudioSuppressed == true
        }
        guard !shutdownInProgress, !shutdownComplete else { throw AutomationError.notReady }
        let titles = DisplayTitleResolver.system.resolved()
        let displayRow = available.first { $0.displayId == resolvedID }
        let displayTitle = displayRow.map { titles.title($0.title, displayId: $0.displayId) } ?? resolvedID
        let wallpaperID = store.shownWallpaperID(on: resolvedID)
        let entry = wallpaperID.flatMap { id in store.librarySnapshot.wallpapers.first { $0.id == id } }
        let playback = store.displayPlayback(for: resolvedID)
        let favorites = PanelPreferences.favorites()
        return AppAutomation.CurrentWallpaperStatus(
            displayID: resolvedID,
            displayTitle: displayTitle,
            wallpaperID: wallpaperID,
            wallpaperTitle: entry?.title ?? wallpaperID,
            wallpaperKind: entry.map { AppAutomation.WallpaperKind($0.kind) },
            isFavorite: wallpaperID.map(favorites.contains) ?? false,
            isPlaying: playback.isPlaying,
            isMuted: muted,
            isPresentationMode: presentationMode?.isActive ?? false,
            playbackStatus: playback.status)
    }

    /// Event-driven update of `status.json`; unchanged snapshots do not touch disk.
    func publishAutomationStatus() {
        guard let store, let writer = automationStatusWriter, !shutdownInProgress, !shutdownComplete else { return }
        let titles = DisplayTitleResolver.system.resolved()
        let favorites = PanelPreferences.favorites()
        let libraryByID = Dictionary(
            store.librarySnapshot.wallpapers.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let displays = Self.availableAutomationDisplays(store: store).map { row -> AutomationStatusWriter.DisplayStatus in
            let wallpaperID = store.shownWallpaperID(on: row.displayId)
            let entry = wallpaperID.flatMap { libraryByID[$0] }
            return AutomationStatusWriter.DisplayStatus(
                displayID: row.displayId,
                displayTitle: titles.title(row.title, displayId: row.displayId),
                wallpaperID: wallpaperID,
                wallpaperTitle: entry?.title ?? wallpaperID,
                wallpaperKind: entry.map { AppAutomation.WallpaperKind($0.kind).rawValue },
                isFavorite: wallpaperID.map(favorites.contains) ?? false)
        }
        let state = AutomationStatusWriter.State(
            isPlaying: store.appSnapshot.playbackState == .playing,
            isPaused: store.appSnapshot.playbackState == .paused,
            isMuted: PlaybackPreferences.shared.wallpapersMuted,
            isPresentationMode: presentationMode?.isActive ?? false,
            desktopWidgetsHidden: desktopWidgetsHidden,
            displays: displays)
        writer.update(state)
    }
}
