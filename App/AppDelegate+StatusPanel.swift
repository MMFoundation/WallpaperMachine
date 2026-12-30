import AppKit

/// What a click on the status item opens: the menu bar panel (`StatusPanelPopover`) or the menu,
/// as Settings › General says. A right click or a Control-click opens the menu either way, and so
/// does VoiceOver's Show Menu action, so every menu command stays reachable. The panel reads the
/// same input as the menu and runs its commands down the same paths (`StatusPanelSource`).
extension AppDelegate: StatusPanelSource {
    /// With the menu chosen, the item carries the menu itself, so it opens on the press as it always
    /// has. With the panel, the release of either button comes to `statusItemClicked`.
    func configureStatusItemClick() {
        guard let item = statusItem, let button = item.button else { return }
        switch StatusItemClick.current() {
        case .menu:
            statusPanel.close()
            item.menu = statusMenu
            button.setAccessibilityCustomActions(nil)
        case .panel:
            item.menu = nil
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(
                    name: String(localized: "Show Menu"), target: self,
                    selector: #selector(showStatusMenuForAccessibility)),
            ])
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showStatusMenu()
        } else if statusPanel.toggle(from: sender) {
            // As opening the menu does: the panel then shows what the renderer reports now.
            refreshStoreSnapshot()
        }
    }

    /// Opens the menu under the icon, as a click on an item that carries it does, then gives the
    /// left click back to the panel. Tracking the menu has ended when `performClick` returns.
    func showStatusMenu() {
        guard let item = statusItem, let menu = statusMenu, let button = item.button else { return }
        statusPanel.close()
        item.menu = menu
        button.performClick(nil)
        if StatusItemClick.current() == .panel { item.menu = nil }
    }

    @objc private func showStatusMenuForAccessibility() -> Bool {
        showStatusMenu()
        return true
    }

    // MARK: StatusPanelSource

    func statusPanelInput() -> StatusPanelModel.Input {
        let menu = statusMenuInput(includingDownloads: false)
        guard let store, !shutdownInProgress, !shutdownComplete else {
            return StatusPanelModel.Input(menu: menu, library: [], update: AppUpdateNotice(status: updates.status))
        }
        let held = store.allHeldWallpaperIDs
        let library = store.librarySnapshot.wallpapers.map { entry in
            StatusPanelModel.Wallpaper(
                id: entry.id, title: entry.title, kind: LibraryRow.Kind(entry.kind),
                previewFile: entry.previewPath.map { URL(fileURLWithPath: $0, isDirectory: false) },
                isPlayable: entry.supported && !held.contains(entry.id))
        }
        let switching = menu.displays.map(\.id).filter {
            store.commands.isActive(slot: BridgeStore.activationSlot(displayId: $0))
        }
        let installedIDs = Set(library.map(\.id))
        let collections = WallpaperCollectionStore.shared.collections
        var playlists: [String: StatusPanelModel.PlaylistBadge] = [:]
        var playback: [String: DisplayPlayback] = [:]
        var changes: [String: WallpaperChangeStatus] = [:]
        for display in menu.displays {
            playback[display.id] = store.displayPlayback(for: display.id)
            changes[display.id] = WallpaperChangeStatus.current(display: display.id, store: store)
            let playlist = PlaylistStore.shared.playlist(for: display.id)
            if let badge = StatusPanelModel.playlistBadge(
                for: playlist,
                isHeld: PlaylistStore.shared.holds[display.id] != nil,
                collections: collections,
                installedIDs: installedIDs
            ) {
                playlists[display.id] = badge
            }
        }
        return StatusPanelModel.Input(
            menu: menu, library: library, favorites: PanelPreferences.favorites(),
            playsPreviewsOnHover: PanelPreferences.playsLibraryPreviewsOnHover(),
            hold: statusPanelHold(store: store), switching: Set(switching),
            playbackByDisplay: playback, changeByDisplay: changes,
            playlists: playlists, savedPlaylists: PlaylistStore.shared.plans,
            targetDisplayID: controlPanelNavigation.targetDisplayID,
            snapshotRevision: store.snapshotRevision, libraryRevision: store.libraryRefreshRevision,
            update: AppUpdateNotice(status: updates.status))
    }

    func validateStatusPanelTarget(_ display: WallpaperDisplayTarget) throws {
        try statusPanelStore().validateActivationTarget(display.id, expectedPhysicalID: display.physicalID)
    }

    func performStatusPanel(_ command: StatusPanelModel.Command) async throws {
        switch command {
        case .menu(let menuCommand):
            guard statusMenuCommandCanRun(menuCommand) else { return }
            if let automation = menuCommand.automation {
                try await performStatusPanelAutomation(automation)
            } else {
                openStatusMenuDestination(menuCommand)
            }
        case .setWallpapersMuted(let muted):
            try await performStatusPanelAutomation(muted ? .mute : .unmute)
        case .playlist(let action, let display):
            try await action.perform(on: display, bridge: statusPanelStore(), playlists: .shared,
                                     collections: .shared, automations: .shared)
        case .toggleFavorite, .setVolume, .setMuted, .setScalingMode, .setScalingFactor:
            try await performStatusPanelWallpaper(command)
        case .openWallpaperInInspector(let wallpaper, let display):
            openStatusPanelWallpaperInInspector(wallpaper, on: display)
        case .recoverPlayback(let expected):
            let store = try statusPanelStore()
            guard store.displayPlayback(for: expected.displayID) == expected else {
                throw WallpaperDisplayLayoutError.changed
            }
            if expected.recovery == .displays || expected.recovery == .playback {
                controlPanelNavigation.revealSettingsSection(expected.recovery == .displays ? .displays : .playback)
                showControlPanel(selection: .settings)
            } else {
                try await store.recoverDisplayPlayback(expected)
            }
        case .retryAutomation(let expected, let key):
            let store = try statusPanelStore()
            try store.validateActivationTarget(expected.displayID, expectedPhysicalID: expected.physicalDisplayID)
            guard store.displayPlayback(for: expected.displayID) == expected,
                  WallpaperAutomationStore.shared.retry(expected.displayID, expectedKey: key) else {
                throw WallpaperDisplayLayoutError.changed
            }
        case .openSettings:
            openSettings()
        case .openUpdates:
            checkForUpdates()
        case .quit:
            exitApplication()
        }
    }

    private func performStatusPanelWallpaper(_ command: StatusPanelModel.Command) async throws {
        switch command {
        case .toggleFavorite(let id):
            // Not a renderer command, so it does not wait behind one, as the panel's heart does not.
            try PanelPreferences.toggleFavorite(try statusPanelWallpaper(id, store: statusPanelStore()),
                                                in: ClientPreferences.defaults)
        case .setVolume(let id, let display, let volume):
            let value = try PanelValueRules.volume(volume)
            try await editStatusPanelWallpaper(id, on: display) { store, _ in
                try await store.setVolumeAsync(wallpaperId: id, volume: value, keepingOpenOptions: true)
            }
        case .setMuted(let id, let display, let muted):
            try await editStatusPanelWallpaper(id, on: display) { store, _ in
                try await store.setMutedAsync(wallpaperId: id, muted: muted, keepingOpenOptions: true)
            }
        case .setScalingMode(let id, let display, let mode):
            try await editStatusPanelWallpaper(id, on: display) { store, _ in
                try await store.setScalingModeAsync(
                    wallpaperId: id, displayId: display.id, mode: mode, keepingOpenOptions: true)
            }
        case .setScalingFactor(let id, let display, let factor):
            let value = try PanelValueRules.scalingFactor(factor)
            try await editStatusPanelWallpaper(id, on: display) { store, target in
                try await store.saveDisplayScalingFactorAsync(value, target: target)
            }
        default:
            break
        }
    }

    private func openStatusPanelWallpaperInInspector(_ wallpaper: String, on display: String) {
        if let store, store.settingsSnapshot.displays.contains(where: {
            $0.displayId == display && $0.isIndependent
        }) {
            controlPanelNavigation.targetDisplayID = display
        }
        controlPanelNavigation.revealWallpaper(wallpaper)
        showControlPanel(selection: .wallpaper)
    }

    func statusPanelOptions(of wallpaperID: String) async throws -> StatusPanelModel.Options {
        let store = try statusPanelStore()
        let options = try await store.wallpaperOptionsSnapshotAsync(wallpaperId: wallpaperID)
        return StatusPanelModel.Options(
            volume: .init(wallpaperID: wallpaperID, volume: Double(options.volume), muted: options.muted),
            scaling: Dictionary(
                options.displayConfigurations.map { ($0.displayId, .init(mode: $0.scalingMode, factor: $0.scalingFactor)) },
                uniquingKeysWith: { first, _ in first }))
    }

    var statusPanelEnergy: MenuBarEnergyMeter? { menuBarEnergy }

    // MARK: Helpers

    /// As `runAutomation` runs a menu item's command, but awaited, so the panel can say what failed.
    /// A failure shows at the foot of the menu too.
    private func performStatusPanelAutomation(_ command: AutomationCommand) async throws {
        do {
            try await AppAutomation.shared.perform(command)
            lastError = nil
            rebuildMenu()
        } catch {
            lastError = error
            AppLog.warn("\(String(describing: command)) failed: \(error.localizedDescription)")
            rebuildMenu()
            throw error
        }
    }

    private func statusPanelStore() throws -> BridgeStore {
        guard let store, !shutdownInProgress, !shutdownComplete else { throw AutomationError.notReady }
        return store
    }

    private func statusPanelWallpaper(_ id: String, store: BridgeStore) throws -> String {
        guard store.librarySnapshot.wallpapers.contains(where: { $0.id == id }) else {
            throw WallpaperActionError(message: L("This wallpaper is no longer installed. Refresh your library."))
        }
        return id
    }

    /// Capture the control's display before queuing. Even "primary" can refer to a
    /// different screen after a display refresh, with the same wallpaper on it.
    private func editStatusPanelWallpaper(
        _ id: String, on display: WallpaperDisplayTarget,
        edit: @MainActor (BridgeStore, BridgeStore.DisplayEditTarget) async throws -> Void
    ) async throws {
        let store = try statusPanelStore()
        let target = try store.displayEditTarget(display.id, expecting: id)
        guard target.physicalID == display.physicalID else { throw WallpaperDisplayLayoutError.changed }
        try await store.commands.run {
            try store.validateDisplayEditTarget(target)
            _ = try self.statusPanelWallpaper(id, store: store)
            try await edit(store, target)
        }
    }

    /// What holds every wallpaper still besides the user's Pause (`StatusPanelModel.hold`). The
    /// drive's status is observable, so an open panel follows its going and coming back. Sleep and a
    /// locked session are not offered, since nobody sees the panel then.
    private func statusPanelHold(store: BridgeStore) -> StatusPanelModel.Hold? {
        return StatusPanelModel.hold(
            libraryDriveDisconnected: LibraryDriveStatus.shared.disconnectedRoot != nil,
            condition: SystemConditionState.shared.engaged.strongestRuleAction,
            onBatteryPauses: store.appSnapshot.autoPausedForBattery,
            presentation: presentationPolicy.flatMap { $0.isUnattended ? nil : $0.globalPresentation })
    }
}
