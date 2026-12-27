import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import WallpaperMachine

/// Dropping a dragged wallpaper on a playlist's list, delivered to the page as AppKit does. The page is
/// drawn in a window that is never shown.
@MainActor
final class PlaylistDropTests: PanelTestCase {
  func testAWallpaperLandsInTheGapItIsLetGoIn() async throws {
    try await withPanel { panel in
      try await ShellFixtures.seed(panel.store, bridge: panel.bridge)
      let controller = panel.controller
      let ids = controller.libraryRows.prefix(3).map(\.id)
      // A wallpaper that left the library keeps its place and has no row.
      let playlist = try await controller.createPlaylist(with: ids)
      try panel.playlists.updatePlan(playlist) { $0.wallpaperIDs.insert("gone", at: 1) }
      controller.playlistsPage.show(playlist)
      let page = NSHostingView(
        rootView: PlaylistsPage()
          .environment(controller)
          .environment(\.panelImages, controller.images)
          .panelTheme(theme: controller.theme, locale: PanelLocale.shared))
      page.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
      let window = NSWindow(contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = page
      defer {
        window.contentView = nil
        window.close()
      }
      @MainActor func listed() -> [String] { panel.playlists.plan(id: playlist)?.playlist.wallpaperIDs ?? [] }
      /// Drops `id` just inside the upper or lower edge of the row of `target`.
      @MainActor func drop(_ id: String, on target: String, below: Bool) async throws {
        page.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let row = try XCTUnwrap(
          AccessibilityElement.everything(in: page).first { $0.identifier == "playlist-wallpaper-\(target)" })
        let drag = PageDrag(window: window)
        defer { drag.draggingPasteboard.releaseGlobally() }
        let type = NSPasteboard.PasteboardType(UTType.data.identifier)
        drag.draggingPasteboard.declareTypes([type], owner: nil)
        drag.draggingPasteboard.setData(
          try JSONSerialization.data(withJSONObject: ["plan": playlist, "id": id, "expected": listed()]), forType: type)
        drag.draggingLocation = window.convertPoint(
          fromScreen: NSPoint(x: row.frame.midX, y: below ? row.frame.minY + 2 : row.frame.maxY - 2))
        let destination = try XCTUnwrap(
          page.descendants.first { !$0.registeredDraggedTypes.isEmpty && $0.draggingEntered(drag) != [] })
        XCTAssertEqual(destination.draggingUpdated(drag), .move)
        XCTAssertTrue(destination.prepareForDragOperation(drag))
        XCTAssertTrue(destination.performDragOperation(drag))
        destination.concludeDragOperation(drag)
      }
      try await drop(ids[0], on: ids[2], below: true)
      try await panel.waitUntil { listed() == ["gone", ids[1], ids[2], ids[0]] }
      try await drop(ids[2], on: ids[1], below: false)
      try await panel.waitUntil { listed() == ["gone", ids[2], ids[1], ids[0]] }
    }
  }
}

extension NSView {
  fileprivate var descendants: [NSView] { [self] + subviews.flatMap(\.descendants) }
}

private final class PageDrag: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingLocation = NSPoint.zero
  var draggingFormation = NSDraggingFormation.default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  let draggingSourceOperationMask: NSDragOperation = .move
  var draggedImageLocation: NSPoint { draggingLocation }
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let draggingSequenceNumber = 1
  let springLoadingHighlight = NSSpringLoadingHighlight.none

  init(window: NSWindow) { draggingDestinationWindow = window }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
