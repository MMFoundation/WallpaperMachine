import AppKit
import XCTest

@testable import WallpaperMachine

/// Active temporary overrides and automatic selection modes surfaced in Now Playing.
@MainActor
final class NowPlayingAutomationTests: PanelTestCase {
  private func assertAutomation(
    _ controller: PanelController, _ title: String, symbol: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let automation = try XCTUnwrap(NowPlayingAutomation(controller: controller), file: file, line: line)
    XCTAssertEqual(automation.shortTitle, title, file: file, line: line)
    XCTAssertEqual(automation.systemImage, symbol, file: file, line: line)
    XCTAssertNotNil(
      NSImage(systemSymbolName: automation.systemImage, accessibilityDescription: nil),
      file: file, line: line)
  }

  func testNowPlayingAutomationSurfacesOverridesAheadOfPlaylistsAndRulesWhenPlaylistIsOff() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      XCTAssertNil(NowPlayingAutomation(controller: controller))

      try await controller.setAutomationMode(.schedule, display: "primary")
      try assertAutomation(controller, L("Time schedule"), symbol: "calendar.badge.clock")
      XCTAssertTrue(
        NowPlayingBar.displayName(controller.nowPlaying, controller: controller)
          .hasSuffix("· \(L("Time schedule"))"))

      // An active playlist outranks a non-override rule in the compact subtitle.
      panel.playlists.update("primary") { $0.mode = .dayNight }
      XCTAssertTrue(
        NowPlayingBar.displayName(controller.nowPlaying, controller: controller)
          .hasSuffix("· \(L("Day and night"))"))

      // Temporary overrides (Focus, App rules, Battery) outrank both playlists and schedules.
      panel.automations.setStatus(on: "primary", next: nil, focused: false, activeOverride: .app)
      let appOverride = try XCTUnwrap(NowPlayingAutomation(controller: controller))
      XCTAssertTrue(appOverride.isOverride)
      try assertAutomation(controller, L("App rules"), symbol: "app.badge")
      XCTAssertTrue(
        NowPlayingBar.displayName(controller.nowPlaying, controller: controller)
          .hasSuffix("· \(L("App rules"))"))

      panel.automations.setStatus(on: "primary", next: nil, focused: true, activeOverride: .focus)
      try assertAutomation(controller, L("Focus"), symbol: "moon.fill")
      panel.automations.setStatus(on: "primary", next: nil, focused: false, activeOverride: .battery)
      try assertAutomation(controller, L("Battery"), symbol: "battery.25")
    }
  }

  func testNowPlayingAutomationUsesValidSymbolsAndIgnoresMirroredOrDisabledDisplays() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      try await controller.setAutomationMode(.appearance, display: "primary")
      try assertAutomation(controller, L("Follow system appearance"), symbol: "circle.lefthalf.filled")

      panel.store.settingsSnapshot.displays[0].mode = .mirror
      XCTAssertNil(NowPlayingAutomation(controller: controller))
      panel.store.settingsSnapshot.displays[0].mode = .standalone
      panel.store.settingsSnapshot.displays[0].enabled = false
      XCTAssertNil(NowPlayingAutomation(controller: controller))
    }
  }

  func testDesktopChoicesWinBeforeStackedRulesAndDesktopOneIsOnlyInheritedWithoutARule() async throws {
    var topology = WallpaperDisplaySpaces(
      displayUUID: "screen", spaces: [.init(id: "a", number: 1), .init(id: "b", number: 2)],
      current: "b")
    let spaces = WallpaperSpaceMonitor(provider: { ["1": topology] })
    spaces.refresh()
    defer { spaces.stop() }
    try await withPanel(spaces: spaces) { panel in
      panel.configureDisplays()
      panel.store.settingsSnapshot.displays[0].title = "Main (1 - Primary)"
      let controller = panel.controller
      try panel.automations.update("primary") {
        $0.spacesEnabled = true
        $0.mode = .schedule
        $0.spaces["a"] = WallpaperAutomationTarget(kind: .wallpaper, id: "first")
      }
      try assertAutomation(controller, L("Time schedule"), symbol: "calendar.badge.clock")
      try await controller.setAutomationRuleMode(.appearance)
      try assertAutomation(controller, L("Follow system appearance"), symbol: "circle.lefthalf.filled")
      try await controller.setAutomationRuleMode(.off)
      try assertAutomation(controller, L("Wallpaper per Desktop"), symbol: "menubar.dock.rectangle")

      try await controller.setAutomationRuleMode(.schedule)
      topology.current = "a"
      spaces.refresh()
      try assertAutomation(controller, L("Wallpaper per Desktop"), symbol: "menubar.dock.rectangle")
      topology.current = nil
      spaces.refresh()
      XCTAssertNil(NowPlayingAutomation(controller: controller), "No desktop visit while full screen")
    }
  }
}
