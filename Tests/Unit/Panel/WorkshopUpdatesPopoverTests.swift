import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class WorkshopUpdatesPopoverTests: MediaPanelTestCase {
  private func updatesPanel(gate: AsyncGate? = nil) throws -> BrowsingPanel {
    let installedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let installed = [("123", "Night 10"), ("222", "Night 2"), ("333", "Current"), ("444", "Removed")]
    let items = installed.map { id, title in
      WorkshopItem(id: id, title: title, creator: "", summary: "", previewURL: nil,
                   tags: ["Video"], size: 1, subscriptions: 0,
                   timeUpdated: id == "333" ? installedAt : installedAt.addingTimeInterval(3600))
    }
    let updates = WorkshopUpdateStore(defaults: try TemporaryDefaults.make(for: self).defaults, fetch: { _ in
      await gate?.wait()
      return items
    }, now: { installedAt })
    let panel = try makeBrowsingPanel(service: WorkshopService(session: OfflineSteamProtocol.session()), updates: updates)
    panel.controller.markWelcomeSeen()
    for (id, _) in installed { updates.recordInstalled(id) }
    panel.store.librarySnapshot.wallpapers = installed.map { id, title in
      BridgeWallpaperEntry(id: id, title: title, kind: .video, supported: true,
                           active: false, selected: false, previewPath: nil)
    }
    return panel
  }

  func testLibraryListsEveryInstalledUpdateRegardlessOfFiltersAndKeepsTheOpenAnchorWhenFinished() async throws {
    let gate = AsyncGate()
    defer { gate.open() }
    let panel = try updatesPanel(gate: gate)
    let controller = panel.controller
    let shell = controller.shell
    XCTAssertFalse(WorkshopUpdatesToolbarButton.isActive(in: controller))
    try await controller.checkWorkshopUpdates()
    XCTAssertTrue(controller.workshopUpdates.isChecking)
    XCTAssertFalse(WorkshopUpdatesToolbarButton.isActive(in: controller), "no badge for an initial check")
    gate.open()
    try await waitFor { !controller.workshopUpdates.isChecking }

    panel.store.librarySnapshot.wallpapers.removeAll { $0.id == "444" }
    controller.library.setText("not a match")
    XCTAssertTrue(controller.library.visibleRows.isEmpty)
    XCTAssertEqual(controller.workshopUpdateRows.map(\.id), ["222", "123"])
    XCTAssertEqual(controller.workshopUpdates.count, 2)
    XCTAssertTrue(WorkshopUpdatesToolbarButton.isActive(in: controller))
    for page: SidebarSelection in [.workshop, .pixiv, .settings] {
      controller.navigation.selection = page
      XCTAssertFalse(WorkshopUpdatesToolbarButton.isActive(in: controller))
    }
    controller.navigation.selection = .wallpaper

    let updates = shell.popover(.workshopUpdates)
    let history = shell.popover(.history)
    history.wrappedValue = true
    updates.wrappedValue = true
    history.wrappedValue = false
    XCTAssertTrue(updates.wrappedValue)
    XCTAssertTrue(shell.blocksSupportPrompt)

    panel.workshop.updates.recordInstalled("222")
    XCTAssertEqual(controller.workshopUpdateRows.map(\.id), ["123"])
    try await controller.dismissWorkshopUpdate(id: "123")
    XCTAssertTrue(controller.workshopUpdateRows.isEmpty)
    XCTAssertEqual(controller.workshopUpdates.count, 0)
    XCTAssertTrue(WorkshopUpdatesToolbarButton.isActive(in: controller), "the empty popover keeps its anchor")
    XCTAssertTrue(shell.handleEscape())
    XCTAssertFalse(updates.wrappedValue)
    XCTAssertFalse(WorkshopUpdatesToolbarButton.isActive(in: controller))
  }

  func testPerItemThenUpdateAllRequestsOnlyOutstandingInstalledItemsAndReopensTheRightSetup() async throws {
    let panel = try updatesPanel()
    let controller = panel.controller
    try await controller.checkWorkshopUpdates()
    try await waitFor { !controller.workshopUpdates.isChecking }
    panel.store.librarySnapshot.wallpapers.removeAll { $0.id == "444" }
    controller.shell.popover(.workshopUpdates).wrappedValue = true
    let first = try XCTUnwrap(controller.libraryRow(id: "222"))
    await controller.library.performWorkshopUpdateAction(for: first)?.value
    XCTAssertEqual(controller.downloadRequestRows.map(\.id), ["222"])
    XCTAssertEqual(controller.workshopUpdateNotice(for: "222")?.action, .continueSetup)
    XCTAssertEqual(controller.workshopUpdateNotice(for: "222")?.setupStage, .setup)
    XCTAssertEqual(controller.workshopUpdatesToRequest.map(\.id), ["123"])

    await controller.library.updateAll().value
    XCTAssertEqual(Set(controller.downloadRequestRows.map(\.id)), ["123", "222"])
    XCTAssertTrue(controller.workshopUpdatesToRequest.isEmpty)
    XCTAssertEqual(controller.workshopUpdateRows.count, 2, "a retained request isn't an installed update")
    let other = try XCTUnwrap(controller.libraryRow(id: "123"))
    await controller.library.performWorkshopUpdateAction(for: other)?.value
    XCTAssertEqual(controller.downloads.target, "123")
    XCTAssertEqual(controller.downloads.resolution?.stage, .setup)
    XCTAssertNil(controller.shell.activePopover)
    XCTAssertNil(controller.errors.message)
  }

  func testActiveAndQueuedUpdatesOpenDownloadsInsteadOfStartingAnotherRequest() async throws {
    let panel = try updatesPanel()
    let controller = panel.controller
    try await controller.checkWorkshopUpdates()
    try await waitFor { !controller.workshopUpdates.isChecking }
    let first = try XCTUnwrap(controller.workshopUpdate(for: "123"))
    let next = try XCTUnwrap(controller.workshopUpdate(for: "222"))
    let steam = try FakeSteam(item: 123, files: [:])
    let session = steam.session(store: MemorySteamTokenStore(SteamTestToken.token()))
    await session.restore()
    let manager = panel.workshop.downloader
    manager.setMaximumConcurrentDownloads(1)
    let library = panel.root.appendingPathComponent("Library")
    manager.startNative(item: first, session: session, library: library) {}
    manager.startNative(item: next, session: session, library: library) {}
    guard case .downloading? = controller.workshopUpdateNotice(for: first.id)?.progress else {
      return XCTFail("the first update should be in progress")
    }
    XCTAssertEqual(controller.workshopUpdateNotice(for: next.id)?.progress, .waiting)
    XCTAssertEqual(controller.workshopUpdatesToRequest.map(\.id), ["444"])
    for id in [first.id, next.id] {
      let updates = controller.shell.popover(.workshopUpdates)
      updates.wrappedValue = true
      let row = try XCTUnwrap(controller.libraryRow(id: id))
      XCTAssertNil(controller.library.performWorkshopUpdateAction(for: row))
      updates.wrappedValue = false
      XCTAssertTrue(controller.downloads.isQueuePopoverOpen, "the older popover's dismissal must not close Downloads")
    }
    XCTAssertTrue(controller.downloadRequestRows.isEmpty)
  }

  private func restoringUpdateRequests() async throws -> PanelController {
    let panel = try updatesPanel()
    panel.store.librarySnapshot.wallpapers.removeAll { $0.id == "444" }
    try await panel.controller.checkWorkshopUpdates()
    try await waitFor { !panel.workshop.updates.isChecking }
    try await panel.controller.updateAllWorkshopItems()

    let steam = try FakeSteam(item: 123, files: [:])
    steam.answersLogOn = false
    let session = steam.session(store: MemorySteamTokenStore(SteamTestToken.token()), timeout: .seconds(60))
    let manager = WorkshopDownloadManager(
      sessionDirectory: panel.root.appendingPathComponent("restored-session"),
      maximumConcurrentDownloads: 1, downloadRegion: { .steamsChoice })
    let workshop = WorkshopStore(
      service: WorkshopService(session: OfflineSteamProtocol.session()), downloader: manager,
      supportDirectory: panel.root, defaults: panel.controller.defaults,
      updates: panel.workshop.updates, nativeSession: session)
    let controller = PanelController(
      store: panel.store, navigation: panel.controller.navigation, workshop: workshop, pixiv: panel.controller.pixiv,
      defaults: panel.controller.defaults, dialogs: panel.dialogs, appLanguage: panel.controller.appLanguage,
      searchTranslation: panel.controller.searchTranslation)
    addTeardownBlock { @MainActor in
      controller.stop()
      await manager.shutdown()
      await workshop.steamCMDSetup.shutdown()
    }
    return controller
  }

  func testRestoredUpdateOpensThePrerequisiteItStillNeeds() async throws {
    let controller = try await restoringUpdateRequests()
    let row = try XCTUnwrap(controller.libraryRow(id: "123"))
    XCTAssertEqual(controller.downloadRequestRow(for: row.id)?.isPaused, true)
    XCTAssertEqual(controller.workshopUpdateNotice(for: row.id)?.action, .continueSetup)
    controller.library.performWorkshopUpdateAction(for: row)
    XCTAssertEqual(controller.downloads.resolution?.stage, .setup)
  }

  func testReadyRestoredUpdateResumesWithoutOpeningSetup() async throws {
    let controller = try await restoringUpdateRequests()
    let row = try XCTUnwrap(controller.libraryRow(id: "123"))
    let session = try XCTUnwrap(controller.workshop.nativeSession)
    await session.restore()
    XCTAssertEqual(controller.downloadRequestRow(for: row.id)?.stage, .ready)
    XCTAssertEqual(controller.workshopUpdateNotice(for: row.id)?.action, .resume)
    let resumed = try XCTUnwrap(controller.library.performWorkshopUpdateAction(for: row))
    await resumed.value
    XCTAssertNil(controller.downloadRequestRow(for: row.id))
    XCTAssertEqual(controller.steamDownloadRow(for: row.id)?.isPending, true)
    XCTAssertFalse(controller.downloads.isDialogOpen)
    XCTAssertEqual(controller.downloadRequestRow(for: "222")?.isPaused, true)
  }

  func testUpdateAllResumesRestoredRequestsWithoutRestartingAnActiveUpdate() async throws {
    let controller = try await restoringUpdateRequests()
    await controller.workshop.nativeSession?.restore()
    XCTAssertEqual(Set(controller.workshopUpdatesToRequest.map(\.id)), ["123", "222"])
    try await controller.resumeDownload(id: "123")
    let manager = controller.workshop.downloader
    let running = try XCTUnwrap(manager.download(for: "123"))
    XCTAssertEqual(controller.workshopUpdatesToRequest.map(\.id), ["222"])

    await controller.library.updateAll().value
    XCTAssertTrue(controller.downloadRequestRows.isEmpty)
    XCTAssertTrue(controller.workshopUpdatesToRequest.isEmpty)
    XCTAssertTrue(manager.download(for: "123") === running)
    XCTAssertEqual(manager.download(for: "222")?.isQueued, true)
    XCTAssertEqual(manager.downloads.count, 2)
    XCTAssertNil(controller.errors.message)
  }

  func testUpdateAllKeepsRestoredRequestsWaitingWhenSetupIsStillMissing() async throws {
    let controller = try await restoringUpdateRequests()
    await controller.library.updateAll().value
    let requests = controller.downloadRequestRows
    XCTAssertEqual(Set(requests.map(\.id)), ["123", "222"])
    XCTAssertTrue(requests.allSatisfy { !$0.isPaused && $0.stage == .setup })
    XCTAssertTrue(controller.workshopUpdatesToRequest.isEmpty)
    XCTAssertTrue(controller.steamDownloadRows.isEmpty)
  }

  func testPopoverControlsAreAccessibleAndActOnTheChosenUpdates() async throws {
    let panel = try updatesPanel()
    let controller = panel.controller
    try await controller.checkWorkshopUpdates()
    try await waitFor { !controller.workshopUpdates.isChecking }
    let hosting = NSHostingView(rootView: WorkshopUpdatesPopover()
      .environment(controller)
      .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 280),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    defer { window.contentView = nil; window.close() }
    func button(_ id: String) throws -> NSObject {
      hosting.layoutSubtreeIfNeeded()
      let elements = AccessibilityElement.everything(in: hosting)
      return try XCTUnwrap(elements.first { $0.role == "AXButton" && $0.identifier == id }?.object)
    }
    let press = NSSelectorFromString("accessibilityPerformPress")
    _ = try button("workshop-updates-details-222").perform(press)
    XCTAssertEqual(controller.navigation.revealedWallpaperID, "222")
    let one = try button("workshop-updates-action-222")
    _ = one.perform(press)
    try await waitFor { controller.downloadRequestRows.map(\.id) == ["222"] }
    let all = try button("workshop-updates-all")
    _ = all.perform(press)
    try await waitFor { Set(controller.downloadRequestRows.map(\.id)) == ["123", "222", "444"] }
    XCTAssertFalse(window.isVisible)
  }

  func testOpeningAWallpapersDetailsClosesThePopoverAndSelectsWithoutApplying() async throws {
    try await withApplyingPanel { panel, bridge, _ in
      let shell = panel.controller.shell
      shell.windowWidthChanged(.compact)
      shell.setFiltersShown(true)
      shell.popover(.workshopUpdates).wrappedValue = true
      panel.navigation.revealWallpaper("c")
      try await XCTUnwrap(shell.adoptWallpaperReveal()).value
      XCTAssertNil(shell.activePopover)
      XCTAssertTrue(shell.isInspectorShown)
      XCTAssertFalse(shell.areFiltersShown)
      XCTAssertEqual(panel.controller.selectedWallpaperID, "c")
      XCTAssertTrue(bridge.applications.isEmpty)
    }
  }
}
