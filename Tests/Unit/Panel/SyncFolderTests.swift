import AppKit
import Foundation
import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class SyncFolderTests: PanelTestCase {
  func testExportUsesTheCurrentWorkshopOriginIndexAndKeepsNumericLocalFavorites() async throws {
    try await withRecordingPanel { panel, _ in
      panel.store.librarySnapshot.wallpapers = [
        OrganizationFixtures.wallpaper("123", title: "Local"),
        OrganizationFixtures.wallpaper("456", title: "Workshop"),
      ]
      panel.store.workshopOrigins.setVerifiedForTesting(["456"])
      panel.controller.favoriteIDs = ["123", "456"]
      let state = panel.controller.makeSyncFolderLocalState()
      XCTAssertEqual(state.verifiedWorkshopIDs, ["456"])
      XCTAssertEqual(state.favorites, ["123", "456"])
      XCTAssertEqual(state.installedWallpaperIDs, ["123", "456"])
    }
  }

  // MARK: - In-place Pull Apply (Merge & Selective Replace)

  func testPanelPushAndPullAppliesInPlaceAcrossAllStoresAndPreservesLocalAutoApply() async throws {
    try await withRecordingPanel { panel, _ in
      let syncDir = panel.root.deletingLastPathComponent().appendingPathComponent(
        "sync-panel-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: syncDir) }

      let service = SyncFolderService(supportRoot: panel.root, storageRoot: panel.root)

      // 1. Seed source snapshot on disk (as if pushed from another Mac).
      let sourceTarget = SetupPackTargetDisplay(
        displayID: "primary", displayUUID: "SRC-MAIN-UUID", title: "Mac Studio Display", isPrimary: true)
      var smart = DisplayPlaylist()
      smart.mode = .rotate
      smart.source = .smart
      smart.smartQuery = SmartPlaylistQuery(requiredTags: ["Anime"], minimumRating: 4)
      var widget = DesktopWidget(id: UUID().uuidString, kind: .text)
      widget.text = "Synced Clock Note"
      widget.placement = .main
      let sourceState = SyncFolderLocalState(
        deviceName: "Mac Studio",
        appVersion: "2.3.0",
        displays: [sourceTarget],
        libraryTitles: ["100001": "Installed Scene", "200002": "Missing Scene"],
        verifiedWorkshopIDs: ["100001", "200002"],
        favorites: ["100001", "200002"],
        collections: [
          WallpaperCollection(id: "src-col-1", name: "Favorites Pack", wallpaperIDs: ["100001", "200002"]),
          WallpaperCollection(id: "src-col-2", name: "Remote Only", wallpaperIDs: ["200002"]),
        ],
        metadata: [
          "100001": WallpaperMetadata(customTags: ["Neon", "Night"], rating: 2, note: "Remote note", excludedFromRotation: true),
          "200002": WallpaperMetadata(customTags: ["Anime"], rating: 5, note: "Must download", excludedFromRotation: false),
        ],
        playlists: [PlaylistPlan(id: "src-plan-1", name: "Anime 4+", playlist: smart)],
        presets: [
          WallpaperPropertyPreset(
            id: UUID().uuidString, wallpaperID: "100001", name: "Studio Preset",
            properties: [WallpaperPresetProperty(id: "bloom", kind: "bool", value: .bool(true), usesDefault: false, retainedPath: nil)])
        ],
        widgets: [widget],
        layouts: [
          WallpaperDisplayLayout(
            name: "Studio Desk",
            assignments: [WallpaperDisplayAssignment(displayID: "primary", displayTitle: "Main", wallpaperID: "100001")],
            autoApplyOnConnect: true)
        ],
        videoTrims: [
          "100001": try VideoTrimRange(startSeconds: 3.0, endSeconds: 9.0),
          "200002": try VideoTrimRange(startSeconds: 1.0, endSeconds: 5.0),
        ]
      )
      _ = try service.push(to: syncDir, state: sourceState)

      // 2. Seed local recipient Mac state (including an armed auto-apply layout).
      panel.store.librarySnapshot.wallpapers = [
        OrganizationFixtures.wallpaper("100001", title: "Installed Scene")
      ]
      panel.store.workshopOrigins.setVerifiedForTesting(["100001"])
      try PanelPreferences.saveFavorites(["100001", "900009"], in: panel.defaults)
      panel.controller.favoriteIDs = ["100001", "900009"]
      _ = try panel.collections.create(name: "Favorites Pack", wallpaperIDs: ["100001"])
      panel.metadata.update("100001") {
        $0 = WallpaperMetadata(customTags: ["Night"], rating: 5, note: "Local note", excludedFromRotation: false)
      }
      let existingAutoLayout = try panel.controller.displayLayouts.save(
        name: "My Own Desk",
        assignments: [WallpaperDisplayAssignment(displayID: "primary", displayTitle: "Main", wallpaperID: "900009")],
        autoApplyOnConnect: true)
      try panel.controller.videoTrim.set(try VideoTrimRange(startSeconds: 0.0, endSeconds: 4.0), for: "100001")

      // 3. Bind sync folder locally and preview pull.
      let bound = try await panel.controller.chooseSyncFolder(url: syncDir, service: service)
      XCTAssertNotNil(bound)
      let preview = try await panel.controller.previewSyncFolderPull(service: service)
      XCTAssertEqual(preview.installedWorkshopItems.map(\.id), ["100001"])
      XCTAssertEqual(preview.missingWorkshopItems.map(\.id), ["200002"])

      // 4. Apply Merge in place without queueing downloads.
      let report = try await panel.controller.applySyncFolderPull(
        preview,
        options: SyncFolderPullOptions(
          selectedCategories: Set(SyncFolderCategory.allCases),
          conflictStrategy: .merge,
          queueMissingDownloadsConfirmed: false
        ),
        service: service
      )
      XCTAssertEqual(report.queuedDownloadsCount, 0)
      XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)

      // Verify in-place merged state across all 8 stores:
      XCTAssertEqual(panel.controller.favoriteIDs, Set(["100001", "200002", "900009"]))
      XCTAssertEqual(Set(panel.collections.collections.map(\.name)), Set(["Favorites Pack", "Remote Only"]))
      let mergedCol = try XCTUnwrap(panel.collections.collections.first { $0.name == "Favorites Pack" })
      XCTAssertEqual(Set(mergedCol.wallpaperIDs), Set(["100001", "200002"]))
      // Local metadata preserved on conflict + tags unioned + new entry added.
      let localMeta = panel.metadata.metadata(for: "100001")
      XCTAssertEqual(localMeta.rating, 5)
      XCTAssertEqual(localMeta.note, "Local note")
      XCTAssertFalse(localMeta.excludedFromRotation)
      XCTAssertEqual(Set(localMeta.customTags), Set(["Night", "Neon"]))
      XCTAssertEqual(panel.metadata.metadata(for: "200002").rating, 5)
      // Smart playlist added.
      XCTAssertTrue(panel.playlists.plans.contains { $0.name == "Anime 4+" && $0.playlist.source == .smart })
      // Preset & widget added.
      XCTAssertTrue(panel.presets.items.contains { $0.name == "Studio Preset" })
      XCTAssertTrue(panel.controller.desktopWidgets.widgets.contains { $0.text == "Synced Clock Note" })
      // Existing auto-apply layout STILL armed, imported layout saved with autoApplyOnConnect: false!
      XCTAssertTrue(try panel.controller.displayLayouts.layout(existingAutoLayout.id).autoApplyOnConnect)
      let importedLayout = try XCTUnwrap(
        panel.controller.displayLayouts.layouts.first { $0.name == "Studio Desk" })
      XCTAssertFalse(importedLayout.autoApplyOnConnect)
      // Local video trim preserved on conflict, new trim added.
      XCTAssertEqual(panel.controller.videoTrim.trimRange(for: "100001")?.startSeconds, 0.0)
      XCTAssertEqual(panel.controller.videoTrim.trimRange(for: "200002")?.startSeconds, 1.0)

      // 5. Selective Replace on ONLY `.videoTrims` replaces video trims while leaving favorites/layouts untouched!
      _ = try await panel.controller.applySyncFolderPull(
        preview,
        options: SyncFolderPullOptions(
          selectedCategories: [.videoTrims],
          conflictStrategy: .replace,
          queueMissingDownloadsConfirmed: false
        ),
        service: service
      )
      XCTAssertEqual(panel.controller.videoTrim.trimRange(for: "100001")?.startSeconds, 3.0)
      XCTAssertEqual(panel.controller.favoriteIDs, Set(["100001", "200002", "900009"]))
      XCTAssertTrue(try panel.controller.displayLayouts.layout(existingAutoLayout.id).autoApplyOnConnect)

      // 6. Push from panel updates lastPushAt in local binding and writes valid snapshot.
      let pushReport = try await panel.controller.pushToSyncFolder(service: service)
      XCTAssertGreaterThan(pushReport.byteCount, 0)
      XCTAssertNotNil(panel.controller.syncFolderBinding()?.lastPushAt)
    }
  }

  private func collectionPlaylist(_ id: String) -> DisplayPlaylist {
    var playlist = DisplayPlaylist()
    playlist.mode = .rotate
    playlist.source = .collection
    playlist.collectionID = id
    return playlist
  }

  private func preview(
    _ snapshot: SyncFolderSnapshot, in panel: PanelFixture, service: SyncFolderService
  ) throws -> SyncFolderPullPreview {
    try service.previewPull(
      data: PortableSetupCodec.makeEncoder().encode(snapshot), folderURL: panel.root,
      localState: panel.controller.makeSyncFolderLocalState())
  }

  func testReplacingCollectionsPreservesLocalIdentitiesAndUnselectedPlaylistDependencies() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      let shared = try panel.collections.create(name: "Calm", wallpaperIDs: ["100"])
      let savedOnly = try panel.collections.create(name: "Saved only", wallpaperIDs: ["200"])
      let activeOnly = try panel.collections.create(name: "Active only", wallpaperIDs: ["300"])
      let unused = try panel.collections.create(name: "Unused")
      let plan = try panel.playlists.savePlan(name: "Morning", playlist: collectionPlaylist(shared.id))
      try panel.playlists.applyPlan(plan.id, to: "primary")
      try panel.playlists.savePlan(name: "Evening", playlist: collectionPlaylist(savedOnly.id))
      panel.playlists.update("secondary") { $0 = collectionPlaylist(activeOnly.id) }
      let originalPlans = panel.playlists.plans
      let originalCopies = panel.playlists.playlists
      let options = SyncFolderPullOptions(selectedCategories: [.collections], conflictStrategy: .replace)
      let identical = try preview(.init(collections: panel.collections.collections), in: panel, service: service)
      try await panel.controller.applySyncFolderPull(identical, options: options, service: service)
      XCTAssertEqual(panel.collections.collection(id: shared.id), shared)

      let changed = WallpaperCollection(id: "foreign", name: "CALM", wallpaperIDs: ["400"])
      let incoming = try preview(.init(collections: [changed]), in: panel, service: service)
      let report = try await panel.controller.applySyncFolderPull(incoming, options: options, service: service)
      XCTAssertEqual(report.collectionsCreatedCount, 0)
      XCTAssertEqual(report.collectionsUpdatedCount, 1)
      XCTAssertFalse(report.notes.isEmpty)
      let saved = WallpaperCollectionStore(defaults: panel.defaults)
      XCTAssertEqual(saved.collection(id: shared.id)?.wallpaperIDs, ["400"])
      XCTAssertEqual(saved.collection(id: savedOnly.id), savedOnly)
      XCTAssertEqual(saved.collection(id: activeOnly.id), activeOnly)
      XCTAssertNil(saved.collection(id: unused.id))
      XCTAssertEqual(panel.playlists.plans, originalPlans)
      XCTAssertEqual(panel.playlists.playlists, originalCopies)
    }
  }

  func testPullingOnlyPlaylistsResolvesSameNamedCollectionsAndKeepsMatchedPlansAttached() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      let local = try panel.collections.create(name: "Calm", wallpaperIDs: ["100"])
      let foreign = WallpaperCollection(id: "remote", name: "calm", wallpaperIDs: ["200"])
      let plan = PlaylistPlan(id: "remote-plan", name: "Morning", playlist: collectionPlaylist(foreign.id))
      let snapshot = SyncFolderSnapshot(collections: [foreign], playlists: [plan])
      let first = try preview(snapshot, in: panel, service: service)
      try await panel.controller.applySyncFolderPull(
        first, options: .init(selectedCategories: [.playlists]), service: service)
      let saved = try XCTUnwrap(panel.playlists.plans.first)
      XCTAssertEqual(saved.playlist.collectionID, local.id)
      try panel.playlists.applyPlan(saved.id, to: "primary")

      let second = try preview(snapshot, in: panel, service: service)
      XCTAssertEqual(second.diff(for: .playlists).unchangedCount, 1)
      try await panel.controller.applySyncFolderPull(
        second, options: .init(selectedCategories: [.playlists], conflictStrategy: .replace), service: service)
      let reopened = PlaylistStore(defaults: panel.defaults)
      XCTAssertEqual(reopened.plans, [saved])
      XCTAssertEqual(reopened.playlist(for: "primary").planID, saved.id)
      XCTAssertEqual(reopened.playlist(for: "primary").collectionID, local.id)
      XCTAssertEqual(panel.collections.collections, [local])
    }
  }

  func testAPullUpdatesAndRemovesPlaylistsOfDisplaysInAFocus() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      func list(_ ids: [String]) -> DisplayPlaylist {
        var playlist = DisplayPlaylist()
        playlist.mode = .rotate
        playlist.source = .list
        playlist.wallpaperIDs = ids
        return playlist
      }
      let changed = try panel.playlists.savePlan(name: "Evening", playlist: list(["100"]))
      let removed = try panel.playlists.savePlan(name: "Gone", playlist: list(["300"]))
      for (display, plan) in ["primary": changed, "secondary": removed] {
        try panel.playlists.applyPlan(plan.id, to: display)
        let before = panel.playlists.playlist(for: display)
        panel.playlists.stop(display)  // A Focus shows a wallpaper of its own.
        try panel.automations.rememberFocus(
          .init(
            key: "focus", before: .init(playlist: before, wallpaperID: "100"),
            expectedPlaylist: panel.playlists.playlist(for: display)), on: display)
      }
      let remote = PlaylistPlan(id: "remote", name: "evening", playlist: list(["200"]))
      let pull = try preview(.init(playlists: [remote]), in: panel, service: service)
      try await panel.controller.applySyncFolderPull(
        pull, options: .init(selectedCategories: [.playlists], conflictStrategy: .replace), service: service)

      var expected = ["primary": list(["200"]), "secondary": list(["300"])]
      expected["primary"]?.planID = changed.id
      for (display, playlist) in expected {
        let record = try XCTUnwrap(panel.automations.focusRestore[display])
        XCTAssertEqual(record.before.playlist, playlist, "what comes back after the Focus")
        XCTAssertEqual(
          record.expectedPlaylist, panel.playlists.playlist(for: display), "the pull is no manual choice")
      }
    }
  }

  func testMissingCollectionSkipsMergeEntryAndProtectsReplacementUntilBothCategoriesArePulled() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      let existing = try panel.playlists.savePlan(name: "Keep", playlist: DisplayPlaylist())
      let source = WallpaperCollection(id: "remote", name: "Chill", wallpaperIDs: ["100"])
      let incoming = PlaylistPlan(id: "remote-plan", name: "Morning", playlist: collectionPlaylist(source.id))
      let independent = PlaylistPlan(id: "independent", name: "Other", playlist: DisplayPlaylist())
      let snapshot = SyncFolderSnapshot(collections: [source], playlists: [incoming, independent])
      let pull = try preview(snapshot, in: panel, service: service)

      let skipped = try await panel.controller.applySyncFolderPull(
        pull, options: .init(selectedCategories: [.playlists], conflictStrategy: .replace), service: service)
      XCTAssertEqual(skipped.playlistsAppliedCount, 0)
      XCTAssertFalse(skipped.notes.isEmpty)
      XCTAssertEqual(panel.playlists.plans, [existing])

      let merged = try await panel.controller.applySyncFolderPull(
        pull, options: .init(selectedCategories: [.playlists]), service: service)
      XCTAssertEqual(merged.playlistsAppliedCount, 1)
      XCTAssertFalse(merged.notes.isEmpty)
      XCTAssertEqual(panel.playlists.plans.map(\.name), ["Keep", "Other"])
      XCTAssertTrue(panel.collections.collections.isEmpty)

      try await panel.controller.applySyncFolderPull(
        pull, options: .init(selectedCategories: [.collections, .playlists], conflictStrategy: .replace),
        service: service)
      let created = try XCTUnwrap(panel.collections.collections.first)
      XCTAssertNotEqual(created.id, source.id)
      XCTAssertEqual(panel.playlists.plans.map(\.name), ["Morning", "Other"])
      XCTAssertEqual(panel.playlists.plans.first?.playlist.collectionID, created.id)
    }
  }

  func testLayoutReplacementWarningAgreesWithPullPlan() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      var local = panel.controller.makeSyncFolderLocalState()
      local.displays = [
        SetupPackTargetDisplay(
          displayID: "primary", title: "Main", isPrimary: true)
      ]
      let source = WallpaperDisplayAssignment(displayID: "primary", displayTitle: "Main", wallpaperID: "100")
      let layout = WallpaperDisplayLayout(name: "Remote", assignments: [source])
      for snapshot in [SyncFolderSnapshot(), SyncFolderSnapshot(layouts: [layout])] {
        let preview = try service.previewPull(
          data: PortableSetupCodec.makeEncoder().encode(snapshot), folderURL: panel.root, localState: local)
        let choices: [[String: String?]] = [[:], ["primary": "primary"], ["primary": nil], ["primary": "offline"]]
        for choice in choices {
          let plan = try service.preparePullPlan(
            preview: preview,
            options: .init(selectedCategories: [.layouts], conflictStrategy: .replace, displayMapping: choice),
            localState: local)
          XCTAssertEqual(
            SyncFolderPullSheet.wouldReplaceLayouts(preview, connected: local.displays, chosen: choice),
            plan.layouts?.replaceAll == true)
        }
      }
    }
  }

  func testReplaceProtectsLocalWidgetsAndLayoutsWhenAllDisplayMappingsAreSkippedOrUnavailable() async throws {
    try await withRecordingPanel { panel, _ in
      let controller = panel.controller
      let service = SyncFolderService(supportRoot: panel.root)
      let localWidget = try controller.desktopWidgets.add(.time)
      let assignment = WallpaperDisplayAssignment(displayID: "primary", displayTitle: "Main", wallpaperID: "100")
      let localLayout = try controller.displayLayouts.save(
        name: "Keep me", assignments: [assignment], autoApplyOnConnect: true)
      var widget = DesktopWidget(kind: .date)
      widget.placement = .display(uuid: "primary", name: "Main")
      let layout = WallpaperDisplayLayout(name: "Incoming", assignments: [assignment])
      let incoming = SyncFolderSnapshot(widgets: [widget], layouts: [layout])
      let preview = try service.previewPull(
        data: PortableSetupCodec.makeEncoder().encode(incoming), folderURL: panel.root,
        localState: controller.makeSyncFolderLocalState())
      let mappings: [[String: String?]] = [["primary": nil], ["primary": "disconnected"]]
      for mapping in mappings {
        let report = try await controller.applySyncFolderPull(
          preview, options: .init(
            selectedCategories: [.layouts, .widgets], conflictStrategy: .replace, displayMapping: mapping),
          service: service)
        XCTAssertEqual(report.layoutsAppliedCount, 0)
        XCTAssertEqual(report.widgetsAppliedCount, 0)
        XCTAssertEqual(report.notes.count, 2)
        XCTAssertEqual(controller.displayLayouts.layouts, [localLayout])
        XCTAssertEqual(controller.desktopWidgets.widgets, [localWidget])
      }

      let empty = try service.previewPull(
        data: PortableSetupCodec.makeEncoder().encode(SyncFolderSnapshot()), folderURL: panel.root,
        localState: controller.makeSyncFolderLocalState())
      try await controller.applySyncFolderPull(
        empty, options: .init(selectedCategories: [.layouts, .widgets], conflictStrategy: .replace), service: service)
      XCTAssertTrue(controller.displayLayouts.layouts.isEmpty)
      XCTAssertTrue(controller.desktopWidgets.widgets.isEmpty)
    }
  }

  // MARK: - Explicit Opt-In Download Confirmation Gate

  func testOfflinePullKeepsLocalChangesAndExplainsWhyNoDownloadsWereQueued() async throws {
    try await withRecordingPanel { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      let snapshot = SyncFolderSnapshot(workshopItems: [.init(id: "111")], favorites: ["111"])
      let incoming = try preview(snapshot, in: panel, service: service)
      panel.dialogs.confirmAnswer = true
      let result = try await panel.controller.applySyncFolderPull(
        incoming, options: .init(selectedCategories: [.favorites], queueMissingDownloadsConfirmed: true), service: service)
      XCTAssertTrue(result.favoritesApplied)
      XCTAssertTrue(panel.controller.favoriteIDs.contains("111"))
      XCTAssertEqual(result.queuedDownloadsCount, 0)
      XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
      XCTAssertTrue(result.notes.contains(L("Steam couldn’t verify the missing wallpapers. No downloads were queued.")))
    }
  }

  func testPullHonorsRequiredRatingsAndRejectsADifferentAccountAtConfirmation() async throws {
    let steam = WorkshopDetailsStub()
    defer { steam.invalidate() }
    steam.rows = [
      "111": WorkshopDetailsStub.row("111", title: "Allowed", tags: ["Video", "Everyone"]),
      "222": WorkshopDetailsStub.row("222", title: "Unrated", tags: ["Video"]),
    ]
    try await withRecordingPanel(workshopService: steam.service) { panel, _ in
      let service = SyncFolderService(supportRoot: panel.root)
      let snapshot = SyncFolderSnapshot(workshopItems: [.init(id: "111"), .init(id: "222")])
      let incoming = try preview(snapshot, in: panel, service: service)
      panel.workshop.tags = ["Everyone"]
      let options = SyncFolderPullOptions(selectedCategories: [], queueMissingDownloadsConfirmed: true)
      panel.dialogs.confirmAnswer = true
      panel.dialogs.onConfirm = { panel.workshop.username = "other-user" }
      let stale = try await panel.controller.applySyncFolderPull(incoming, options: options, service: service)
      panel.dialogs.onConfirm = nil
      XCTAssertTrue(steam.requests.isEmpty)
      XCTAssertEqual(stale.queuedDownloadsCount, 0)
      XCTAssertTrue(stale.notes.contains(L("Your filters, list or Steam account changed. Refresh before queueing.")))

      let current = try await panel.controller.applySyncFolderPull(incoming, options: options, service: service)
      XCTAssertEqual(current.queuedDownloadsCount, 1)
      XCTAssertTrue(current.notes.contains(L("Hidden by age filters") + " · 1"))
      XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["111"])
      XCTAssertEqual(panel.workshop.downloadRequests.first?.ageFilter?.required, ["everyone"])
    }
  }

  func testPullRequiresExplicitConfirmationBeforeQueueingMissingWorkshopDownloads() async throws {
    let steam = WorkshopDetailsStub()
    defer { steam.invalidate() }
    steam.rows = [
      "200002": WorkshopDetailsStub.row("200002", title: "One", tags: ["Everyone", "Video"]),
      "300003": WorkshopDetailsStub.row("300003", title: "Two", tags: ["Video"]),
    ]
    try await withRecordingPanel(workshopService: steam.service) { panel, _ in
      let syncDir = panel.root.deletingLastPathComponent().appendingPathComponent(
        "sync-confirm-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: syncDir) }

      let service = SyncFolderService(supportRoot: panel.root, storageRoot: panel.root)
      panel.store.librarySnapshot.wallpapers = [
        OrganizationFixtures.wallpaper("100001", title: "Already Installed")
      ]
      panel.store.workshopOrigins.setVerifiedForTesting(["100001"])
      let source = SyncFolderLocalState(
        libraryTitles: ["100001": "Already Installed", "200002": "Missing One", "300003": "Missing Two"],
        verifiedWorkshopIDs: ["100001", "200002", "300003"],
        favorites: ["100001", "200002", "300003"]
      )
      _ = try service.push(to: syncDir, state: source)

      let preview = try await panel.controller.previewSyncFolderPull(from: syncDir, service: service)
      XCTAssertEqual(preview.installedWorkshopItems.map(\.id), ["100001"])
      XCTAssertEqual(Set(preview.missingWorkshopItems.map(\.id)), Set(["200002", "300003"]))

      // 1. Default options (queueMissingDownloadsConfirmed == false): NEVER queues.
      let reportOff = try await panel.controller.applySyncFolderPull(
        preview,
        options: SyncFolderPullOptions(selectedCategories: [.favorites], queueMissingDownloadsConfirmed: false),
        service: service
      )
      XCTAssertEqual(reportOff.queuedDownloadsCount, 0)
      XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)

      // 2. Opt-in checked, but user cancels confirmation dialog: still ZERO downloads queued.
      panel.dialogs.confirmAnswer = false
      let reportDeclined = try await panel.controller.applySyncFolderPull(
        preview,
        options: SyncFolderPullOptions(selectedCategories: [], queueMissingDownloadsConfirmed: true),
        service: service
      )
      XCTAssertEqual(reportDeclined.queuedDownloadsCount, 0)
      XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
      XCTAssertTrue(steam.requests.isEmpty)

      // 3. Explicit confirmation granted: queues ONLY missing Workshop items (never already-installed 100001).
      panel.dialogs.confirmAnswer = true
      let reportConfirmed = try await panel.controller.applySyncFolderPull(
        preview,
        options: SyncFolderPullOptions(selectedCategories: [], queueMissingDownloadsConfirmed: true),
        service: service
      )
      XCTAssertEqual(reportConfirmed.queuedDownloadsCount, 2)
      XCTAssertEqual(Set(panel.workshop.downloadRequests.map(\.id)), Set(["200002", "300003"]))
      XCTAssertEqual(Set(steam.requests.flatMap { $0 }), Set(["200002", "300003"]))
      XCTAssertTrue(panel.workshop.downloadRequests.allSatisfy { $0.missingOnly == true && $0.ageFilter != nil })
    }
  }

  // MARK: - Panel Zero-Body-I/O & Settings Search Coverage

  func testSyncFolderSectionRendersWithoutBodyDiskIOAndIndexesCleanlyInSettingsSearch() async throws {
    try await withRecordingPanel { panel, _ in
      let controller = panel.controller
      // Point local binding at a nonexistent path: if SwiftUI `body` performed synchronous disk I/O
      // or threw on missing folders, layout would block or fail.
      controller.defaults.set("/nonexistent/sync/folder/path", forKey: SyncFolderBindingStore.folderPathKey)

      let hosting = NSHostingController(
        rootView: SyncFolderSection()
          .environment(controller)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared)
      )
      hosting.sizingOptions = []
      let window = ControlPanelWindow.make(contentViewController: hosting, delegate: nil)
      defer {
        window.contentViewController = nil
        window.close()
      }
      window.setContentSize(NSSize(width: 760, height: 320))
      window.layoutIfNeeded()
      hosting.view.layoutSubtreeIfNeeded()

      // Verify Settings search indexes every SyncFolderSection item with zero registry problems.
      XCTAssertEqual(SettingsRegistry.problems(in: SyncFolderSection.items), [])
      let english = PanelLocale(language: .english, region: nil)
      let index = SettingsIndex(items: SyncFolderSection.items) { english.string(resolving: $0) }

      XCTAssertTrue(SettingsSearch(query: "Cross-Mac sync folder", index: index).shows(SyncFolderSection.syncFolderLocation))
      XCTAssertTrue(SettingsSearch(query: "iCloud Drive", index: index).shows(SyncFolderSection.syncFolderLocation))
      XCTAssertTrue(SettingsSearch(query: "Push now", index: index).shows(SyncFolderSection.syncFolderActions))
      XCTAssertTrue(SettingsSearch(query: "Pull & Review", index: index).shows(SyncFolderSection.syncFolderActions))
      XCTAssertTrue(SettingsSearch(query: "Merge", index: index).shows(SyncFolderSection.syncFolderActions))
      XCTAssertTrue(SettingsSearch(query: "Replace", index: index).shows(SyncFolderSection.syncFolderActions))
    }
  }
}
