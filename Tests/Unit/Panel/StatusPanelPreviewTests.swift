import AppKit
import SwiftUI
import XCTest

@testable import WallpaperMachine

@MainActor
final class StatusPanelPreviewTests: PanelTestCase {
  private typealias Source = StatusPanelControllerTests.Source
  private typealias Preview = StatusPanelPreviews.Source

  private func fixture() throws -> (StatusPanelController, Source) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    let wallpapers: [StatusPanelModel.Wallpaper] = try [("hero.GIF", 2), ("recent.gif", 3), ("still.gif", 1)].map { name, frames in
      let file = root.appendingPathComponent(name)
      try Self.gif(frames: frames, brightness: 0.6).write(to: file)
      return .init(id: name, title: name, kind: .scene, previewFile: file, isPlayable: true)
    }
    let display = StatusMenuModel.Display(
      id: "display", title: "Display", wallpaperID: wallpapers[0].id, canPrevious: true, canNext: true,
      recent: [.init(id: wallpapers[1].id, title: wallpapers[1].title)])
    let source = Source(.init(
      menu: .init(playbackIsCurrent: true, hasActiveWallpapers: true, paused: false, displays: [display], canLockScreen: false),
      library: wallpapers))
    let images = PanelImagePipeline(
      libraryThumbnailCache: WorkshopThumbnailCache(
        directory: root.appendingPathComponent("covers"), fetcher: LibraryPreviewFetcher(root: root), keepsAnimation: false),
      libraryRoot: { root })
    let controller = StatusPanelController(source: source, images: images)
    addTeardownBlock { @MainActor in controller.stop() }
    return (controller, source)
  }

  private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(condition(), file: file, line: line)
  }

  func testPreviewUsesTheCurrentFileAndStampAndHonorsVisibilityMotionAndHoverMode() async throws {
    let (controller, source) = try fixture()
    let hero = source.input.library[0]
    let file = try XCTUnwrap(hero.previewFile)
    func preview(visible: Bool = true, reduced: Bool = false, targeted: Bool = false) -> Preview? {
      controller.previewSource(for: hero, isVisible: visible, reduceMotion: reduced, isTargeted: targeted)
    }
    XCTAssertNil(preview())
    controller.start()
    XCTAssertNil(preview(), "Never request the original before the cover is stamped")
    await controller.settled()
    let first = try XCTUnwrap(preview())
    XCTAssertEqual(first.file, file)
    XCTAssertEqual(controller.cover(for: hero), .libraryCover(file: file, stamp: first.stamp))
    XCTAssertNil(preview(visible: false, targeted: true))
    XCTAssertNil(preview(reduced: true, targeted: true))

    source.input.playsPreviewsOnHover = true
    try await waitUntil { preview() == nil }
    XCTAssertEqual(preview(targeted: true), first)
    try Self.gif(frames: 4, brightness: 0.4).write(to: file)
    source.input.libraryRevision += 1
    try await waitUntil { preview(targeted: true).map { $0.stamp != first.stamp } == true }
    let next = try XCTUnwrap(preview(targeted: true))
    controller.previews.attach(next)
    try await waitUntil { controller.previews[next] != nil }
    XCTAssertEqual(controller.previews[next].flatMap(WorkshopThumbnailCache.frameCount), 4)
    controller.stop()
    XCTAssertNil(preview(targeted: true))
    XCTAssertNil(controller.previews[next], "Closing releases the bytes even before the view is dismantled")
  }

  func testVisibleCopiesShareOneReadUntilTheLastCopyLeaves() async throws {
    let (controller, source) = try fixture()
    controller.start()
    await controller.settled()
    let hero = try XCTUnwrap(controller.previewSource(
      for: source.input.library[0], isVisible: true, reduceMotion: false, isTargeted: false))
    controller.previews.attach(hero)
    try await waitUntil { controller.previews[hero] != nil }
    try FileManager.default.removeItem(at: hero.file)
    controller.previews.attach(hero)
    controller.previews.detach(hero)
    XCTAssertEqual(controller.previews[hero].flatMap(WorkshopThumbnailCache.frameCount), 2)
    controller.previews.detach(hero)
    XCTAssertNil(controller.previews[hero])
  }

  func testArtworkSwitcherAndRecentShowTheirAnimationsWhileSingleFramesKeepTheirCover() async throws {
    try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on for this Mac")
    let (controller, source) = try fixture()
    controller.start()
    await controller.settled()
    let host = NSHostingView(rootView: StatusPanelRoot(controller: controller).environment(\.displayScale, 1))
    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 1000), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func players(in view: NSView) -> [AnimatedPreviewView] {
      view.subviews.flatMap { child in
        if let player = child as? AnimatedPreviewView { return [player] }
        return players(in: child)
      }
    }
    let still = try XCTUnwrap(controller.cover(for: source.input.library[2]))
    try await waitUntil {
      host.layoutSubtreeIfNeeded()
      return players(in: host).map(\.preparedFrameCount).sorted() == [2, 2, 3, 3]
        && controller.images.cachedImage(for: still, maxPixelSize: 72) != nil
    }
    let active = players(in: host)
    controller.stop()
    try await waitUntil {
      host.layoutSubtreeIfNeeded()
      return players(in: host).isEmpty && active.allSatisfy { $0.preparedFrameCount == 0 && !$0.isAnimating }
    }
    XCTAssertFalse(window.isVisible)
  }
}
