import AppKit
import SwiftUI
import XCTest

@testable import WallpaperMachine

/// Dragging a wallpaper to another place in a playlist on the page.
@MainActor
final class PlaylistDropTests: PanelTestCase {
  func testAWallpaperLandsWhereItIsLetGoUnlessThePlaylistChanged() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let ids = controller.libraryRows.prefix(3).map(\.id)
      // A wallpaper that left the library keeps its place and has no row.
      let playlist = try await controller.createPlaylist(with: ids)
      try panel.playlists.updatePlan(playlist) { $0.wallpaperIDs.insert("gone", at: 1) }
      controller.playlistsPage.show(playlist)
      let window = try RowDragWindow(
        PlaylistsPage()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared),
        size: NSSize(width: 760, height: 900))
      defer { window.close() }
      @MainActor func listed() -> [String] { panel.playlists.plan(id: playlist)?.playlist.wallpaperIDs ?? [] }
      /// Drags `id` onto the row of `target`, and past its middle.
      @MainActor func drag(_ id: String, onto target: String) async throws -> CGPoint {
        try await window.settle(.milliseconds(500))
        let elements = AccessibilityElement.everything(in: window.view)
        let row = try XCTUnwrap(elements.first { $0.identifier == "playlist-wallpaper-\(id)" })
        let other = try XCTUnwrap(elements.first { $0.identifier == "playlist-wallpaper-\(target)" })
        let start = window.middle(of: row)
        let end = window.middle(of: other)
        try await window.drag(x: start.x, from: start.y, to: end.y)
        return end
      }
      @MainActor func drop(_ id: String, onto target: String) async throws {
        let end = try await drag(id, onto: target)
        try await window.send(.leftMouseUp, x: end.x, y: end.y)
      }

      try await drop(ids[0], onto: ids[2])
      try await panel.waitUntil { listed() == ["gone", ids[1], ids[2], ids[0]] }
      try await drop(ids[2], onto: ids[1])
      try await panel.waitUntil { listed() == ["gone", ids[2], ids[1], ids[0]] }

      let end = try await drag(ids[0], onto: ids[2])
      let changed = ["gone", ids[2], ids[1], ids[0], "added"]
      try panel.playlists.updatePlan(playlist) { $0.wallpaperIDs = changed }
      try await window.send(.leftMouseUp, x: end.x, y: end.y)
      try await window.settle(.milliseconds(500))
      XCTAssertEqual(listed(), changed, "a drop from an older order is refused")

      try await controller.editPlaylist(playlist, by: .order(.shuffle))
      try await drop(ids[0], onto: ids[2])
      try await window.settle(.milliseconds(500))
      XCTAssertEqual(listed(), changed, "a shuffled playlist has no order to change")
    }
  }
}
