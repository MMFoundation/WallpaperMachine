import AppKit
import XCTest

@testable import WallpaperMachine

/// What a Discover tile wears and what a double-click on it means, from the library, the favorites
/// and the download state together.
@MainActor
final class PanelWorkshopTileTests: MediaPanelTestCase {
  func testTileTapsOnlyReadClickCountOnPrimaryMouseEvents() {
    final class Tap: NSEvent, @unchecked Sendable {
      var kind: EventType = .directTouch
      var count = 2
      var reads = 0
      override var type: EventType { kind }
      override var clickCount: Int { reads += 1; return count }
    }
    let tap = Tap()
    for type: NSEvent.EventType in [.directTouch, .gesture, .keyDown, .mouseMoved, .rightMouseUp] {
      tap.kind = type
      XCTAssertFalse(tap.isTileDoubleClick, "event \(type)")
    }
    XCTAssertEqual(tap.reads, 0, "AppKit raises an exception for a non-mouse clickCount")
    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
      tap.kind = type
      for count in 1...3 {
        tap.count = count
        XCTAssertEqual(tap.isTileDoubleClick, count == 2)
      }
    }
  }

  private func item(
    _ id: String = "222", tags: [String] = ["Video"], preview: String? = nil, collection: Int? = nil,
    creatorID: String? = nil
  ) -> WorkshopItem {
    WorkshopItem(
      id: id, title: "Local video", creator: "Fixture", summary: "", previewURL: preview.flatMap(URL.init(string:)),
      tags: tags, size: 0, subscriptions: 0, creatorID: creatorID, collectionSize: collection)
  }

  private func library(_ id: String, kind: BridgeWallpaperKind = .video) -> BridgeWallpaperEntry {
    BridgeWallpaperEntry(
      id: id, title: id, kind: kind, supported: true, active: false, selected: false, previewPath: nil)
  }

  func testAnItemKnowsItsStillItsMarksAndItsKindLabel() {
    XCTAssertEqual(
      item(preview: "https://images.steamusercontent.com/ugc/a/preview/").thumbnail,
      .steamThumbnail(URL(string: "https://images.steamusercontent.com/ugc/a/preview/")!))
    XCTAssertNil(item(preview: "http://images.steamusercontent.com/ugc/a/").thumbnail, "only https is read")
    XCTAssertNil(item().thumbnail)
    XCTAssertTrue(item(tags: ["Scene", "approved"]).isApproved, "the tag is read in any case")
    XCTAssertFalse(item(tags: ["Scene"]).isApproved)
    XCTAssertTrue(item(collection: 4).isCollection)
    XCTAssertTrue(item(collection: 0).isCollection, "a collection of unknown size is still one")
    XCTAssertFalse(item().isCollection)
    XCTAssertEqual(item(collection: 4).kindLabel, "Collection")
    XCTAssertEqual(item(tags: ["Scene"]).kindLabel, "Scene")
    XCTAssertEqual(item(tags: ["Mature"]).kindLabel, "All types", "no type tag reads All types")
    XCTAssertEqual(item(creatorID: "76561198000000001").authorProfileID, "76561198000000001")
    XCTAssertNil(item(creatorID: "not an id").authorProfileID)
    XCTAssertNil(item().authorProfileID)
    XCTAssertFalse(item(tags: ["Application"]).canRunOnMac)
    XCTAssertTrue(item(tags: ["Web"]).canRunOnMac)
  }

  func testATileWearsTheCheckTheHeartAndTheRingOfItsDownload() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.workshop.selectedItem = wanted
      var tile = controller.workshopTile(for: wanted)
      XCTAssertFalse(tile.isInstalled)
      XCTAssertFalse(tile.isFavorite)
      XCTAssertNil(tile.download)

      panel.store.librarySnapshot.wallpapers = [library("222")]
      try await makeWorkshopVideo("222", in: panel.library, store: panel.store)
      controller.favoriteIDs = ["222"]
      tile = controller.workshopTile(for: wanted)
      XCTAssertTrue(tile.isInstalled)
      XCTAssertTrue(tile.isFavorite)
      XCTAssertEqual(tile.id, "222")

      try await controller.requestDownload(item: wanted)
      XCTAssertNotNil(controller.downloadRequestRow(for: wanted.id))
      tile = controller.workshopTile(for: wanted)
      XCTAssertEqual(tile.download?.kind, .attention, "a request waiting for setup marks the tile")
      XCTAssertEqual(tile.download?.action, .continueSetup)

      let collection = item("900", collection: 3)
      XCTAssertNil(controller.workshopTile(for: collection).download)
    }
  }

  func testALocalNumericProjectReservesThePathWithoutBecomingTheDiscoverItem() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      let folder = panel.library.appendingPathComponent(wanted.id)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let local = Data(#"{"title":"My own movie","type":"video","file":"private.mp4"}"#.utf8)
      let manifest = folder.appendingPathComponent("project.json")
      try local.write(to: manifest)
      try Data("local".utf8).write(to: folder.appendingPathComponent("private.mp4"))
      panel.store.librarySnapshot.wallpapers = [library(wanted.id)]
      await panel.store.workshopOrigins.refresh(library: panel.library, ids: [wanted.id])
      panel.workshop.selectedItem = wanted
      controller.favoriteIDs = [wanted.id]

      XCTAssertTrue(controller.mediaLibraryContains(wanted.id))
      let tile = controller.workshopTile(for: wanted)
      XCTAssertFalse(tile.isInstalled)
      XCTAssertFalse(tile.isFavorite)
      XCTAssertNil(controller.workshopInstalledStill(for: wanted.id))
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select)
      XCTAssertFalse(controller.workshopApplyOffer(for: wanted).isEnabled)
      XCTAssertFalse(controller.canReinstallWorkshopItem(wanted))
      let download = controller.workshopItemDownload(for: wanted)
      XCTAssertEqual(download.action, .occupied)
      XCTAssertFalse(download.offersDownloadAndApply)
      XCTAssertTrue(WorkshopInspectorButton.buttons(for: download).isEmpty)
      XCTAssertTrue(WorkshopInspectorButton.trailingButtons(for: download).isEmpty)

      XCTAssertEqual(try panel.workshop.queueReviewedMissing([wanted], rememberSession: false, bridge: panel.store), 0)
      try await controller.requestDownload(item: wanted, apply: true)
      XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
      XCTAssertFalse(panel.workshop.appliesOnArrival(wanted.id))
      XCTAssertEqual(panel.workshop.downloader.download(for: wanted.id)?.skippedExisting, true)
      XCTAssertFalse(controller.offersShowInDownloads(for: wanted.id))
      XCTAssertNil(controller.workshopUpdateNotice(for: wanted.id))
      XCTAssertEqual(try Data(contentsOf: manifest), local)
    }
  }

  func testDiscoverCannotDeletePreviewOrApplyALocalReplacementBeforeTheOriginRescan() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.store.librarySnapshot.wallpapers = [library(wanted.id)]
      let folder = try await makeWorkshopVideo(wanted.id, in: panel.library, store: panel.store)
      let manifest = folder.appendingPathComponent("project.json")
      let local = Data(#"{"title":"Private movie","type":"video","file":"clip.mp4"}"#.utf8)
      var previews: [String] = []
      panel.store.openPreview = { previews.append($0.wallpaperID) }
      try await controller.previewWallpaper(wanted.id, requiresWorkshopOrigin: true)
      XCTAssertEqual(previews, [wanted.id])
      let offer = controller.workshopApplyOffer(for: wanted)
      XCTAssertTrue(offer.isEnabled)
      XCTAssertTrue(offer.requiresWorkshopOrigin)
      try await controller.setSwitch(.permanentlyDeleteWallpapers, to: true)
      panel.dialogs.confirmAnswer = true
      panel.dialogs.onConfirm = {
        do { try local.write(to: manifest, options: .atomic) }
        catch { XCTFail("Could not replace fixture during confirmation: \(error)") }
      }
      do {
        try await controller.deleteWorkshopItem(wanted.id)
        XCTFail("A confirmation cannot transfer to a replacement project.")
      } catch is WallpaperActionError {}
      XCTAssertEqual(panel.dialogs.confirmations.count, 1)
      XCTAssertEqual(try Data(contentsOf: manifest), local)
      XCTAssertTrue(panel.store.workshopOrigins.contains(wanted.id), "The old index still permits this item.")
      do {
        try await controller.previewWallpaper(wanted.id, requiresWorkshopOrigin: true)
        XCTFail("A stale Workshop preview must not open a private project.")
      } catch is WallpaperActionError {}
      do {
        try await controller.apply(offer)
        XCTFail("A stale Workshop button must not activate a private project.")
      } catch is WallpaperActionError {}
      XCTAssertEqual(previews, [wanted.id])

      await panel.store.workshopOrigins.refresh(library: panel.library, ids: [wanted.id])
      XCTAssertFalse(controller.hasWorkshopInstallation(wanted.id))
      try await controller.previewWallpaper(wanted.id)
      XCTAssertEqual(previews, [wanted.id, wanted.id], "Library preview remains available.")
      panel.dialogs.confirmAnswer = false
      panel.dialogs.onConfirm = nil
      try await controller.delete(wanted.id)
      XCTAssertEqual(panel.dialogs.confirmations.count, 2, "Library removal still reaches confirmation.")
    }
  }

  /// Double-clicking downloads a tile, applies it once it is in the library, and opens a collection.
  func testADoubleClickMeansWhatTheStateOfTheItemCallsFor() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.workshop.selectedItem = wanted
      XCTAssertEqual(controller.workshopDoubleClick(for: item("900", collection: 3)), .openCollection)
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .requestDownload)

      try await controller.requestDownload(item: wanted)
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .continueSetup, "a retained request reopens its dialog")

      panel.workshop.selectedItem = wanted
      panel.store.librarySnapshot.wallpapers = [library("222")]
      try await makeWorkshopVideo("222", in: panel.library, store: panel.store)
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .apply, "in the library, the target can show it")
      panel.store.librarySnapshot.wallpapers = [library("222", kind: .unknown)]
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select, "a type this version cannot run is only selected")
      panel.store.librarySnapshot.wallpapers = [library("222")]
      panel.store.settingsSnapshot.displays[0].mode = .mirror
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select, "a mirror cannot take it")
    }
  }

  /// The inspector's Apply is enabled where a double click on the tile applies, and restarts the
  /// wallpaper instead of applying it where the target display shows it already.
  func testAnInstalledItemsApplyIsOfferedWhereItsDoubleClickAppliesAndReappliesWhatTheTargetShows()
    async throws
  {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.workshop.selectedItem = wanted
      XCTAssertFalse(controller.workshopApplyOffer(for: wanted).isEnabled, "not in the library yet")

      panel.store.librarySnapshot.wallpapers = [library("222")]
      try await makeWorkshopVideo("222", in: panel.library, store: panel.store)
      var offer = controller.workshopApplyOffer(for: wanted)
      XCTAssertTrue(offer.isEnabled)
      XCTAssertFalse(offer.reapplies)
      XCTAssertEqual(offer.key, PanelActionCoordinator.key("activate", id: "222"))
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .apply, "the tile applies it too")

      let target = try XCTUnwrap(panel.store.settingsSnapshot.displays.first?.displayId)
      panel.store.monitorInformationSnapshot.rows = [
        BridgeMonitorInfoRow(
          displayId: target, title: "Primary", wallpaperId: "222", wallpaperTitle: "W",
          mirrorTargetDisplayId: nil, mirrorTargetTitle: nil, scalingMode: "fill", targetFps: "30",
          audioResponse: false)
      ]
      offer = controller.workshopApplyOffer(for: wanted)
      XCTAssertTrue(offer.isEnabled, "what the target shows can be restarted")
      XCTAssertTrue(offer.reapplies)
      XCTAssertEqual(offer.key, PanelActionCoordinator.key("reapplyWallpaper", id: "222"))
      panel.store.monitorInformationSnapshot.rows = []

      panel.store.librarySnapshot.wallpapers = [library("222", kind: .unknown)]
      XCTAssertFalse(controller.workshopApplyOffer(for: wanted).isEnabled, "a type this version cannot run")
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select)

      panel.store.librarySnapshot.wallpapers = [library("222")]
      panel.store.settingsSnapshot.displays[0].mode = .mirror
      XCTAssertFalse(controller.workshopApplyOffer(for: wanted).isEnabled, "a mirror cannot take it")
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select)
    }
  }

  /// With two displays that can take a wallpaper, the Workshop inspector's Apply says in its help
  /// which one it applies to, as the Installed inspector's does; with one, it says only the verb.
  func testAnInstalledItemsApplyNamesTheTargetOnlyWhenAnotherDisplayCouldTakeIt() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.configureDisplays()
      panel.store.librarySnapshot.wallpapers = [library("222")]
      try await makeWorkshopVideo("222", in: panel.library, store: panel.store)
      let named = controller.workshopApplyOffer(for: wanted)
      let name = try XCTUnwrap(named.targetName)
      XCTAssertEqual(name, controller.applyTargetName)
      XCTAssertTrue(named.help.contains(name))
      XCTAssertNotEqual(named.help, named.title)

      panel.store.settingsSnapshot.displays[1].mode = .mirror
      let unnamed = controller.workshopApplyOffer(for: wanted)
      XCTAssertNil(unnamed.targetName)
      XCTAssertEqual(unnamed.help, unnamed.title)
    }
  }

  func testADoubleClickOnADownloadUnderWayOnlySelectsIt() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      panel.workshop.steamCMDSetup.selectExisting(at: panel.executable)
      try await panel.waitUntil { panel.workshop.steamCMDSetup.selectedRuntime != nil }
      let wanted = item()
      panel.workshop.selectedItem = wanted
      panel.workshop.username = "localtest"
      controller.remembersSession = false
      try await controller.requestDownload(item: wanted)
      try await panel.waitUntil { panel.workshop.downloader.download(for: "222")?.isPending == true }
      XCTAssertEqual(controller.workshopDoubleClick(for: wanted), .select)
      XCTAssertEqual(controller.workshopTile(for: wanted).download?.action, .cancel)
    }
  }

  /// A wallpaper that arrived through Download and apply and was left alone says why, until the
  /// target display shows it or the finished downloads are cleared.
  func testAWallpaperThatArrivedAndWasLeftAloneSaysWhyUntilTheTargetShowsIt() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let wanted = item()
      panel.workshop.selectedItem = wanted
      XCTAssertNil(controller.workshopApplyNote(for: "222"))
      try await controller.requestDownload(item: wanted, apply: true)
      // The person chooses another wallpaper for the display before this one arrives.
      panel.reportFromBridge(panel.store.settingsSnapshot)
      panel.store.commands.noteUserChoice(in: [BridgeStore.activationSlot(displayId: "primary")])
      try await panel.workshop.finishInstall(item: wanted, replacing: false, bridge: panel.store)
      await panel.workshop.applyInFlight("222")?.value

      let note = "Downloaded, but not applied because you chose another wallpaper."
      XCTAssertEqual(controller.workshopApplyNote(for: "222"), note)
      XCTAssertEqual(controller.workshopItemDownload(for: wanted).applyNote, note)

      panel.store.monitorInformationSnapshot.rows = [
        BridgeMonitorInfoRow(
          displayId: "primary", title: "Primary", wallpaperId: "222", wallpaperTitle: "W",
          mirrorTargetDisplayId: nil, mirrorTargetTitle: nil, scalingMode: "fill", targetFps: "30",
          audioResponse: false)
      ]
      XCTAssertNil(controller.workshopApplyNote(for: "222"), "the reason is moot once the display shows it")
      XCTAssertNil(controller.workshopItemDownload(for: wanted).applyNote)

      panel.store.monitorInformationSnapshot.rows = []
      XCTAssertEqual(controller.workshopApplyNote(for: "222"), note)
      try await controller.clearDownloads()
      XCTAssertNil(controller.workshopApplyNote(for: "222"), "clearing the finished downloads forgets the note")
    }
  }
}
