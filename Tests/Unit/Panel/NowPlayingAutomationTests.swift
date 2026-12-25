import AppKit
import XCTest

@testable import WallpaperMachine

/// Active temporary overrides and automatic selection modes surfaced in Now Playing.
@MainActor
final class NowPlayingAutomationTests: PanelTestCase {
  func testNowPlayingAutomationSurfacesOverridesAheadOfPlaylistsAndRulesWhenPlaylistIsOff() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      XCTAssertNil(NowPlayingAutomation(controller: controller))

      try await controller.setAutomationMode(.schedule, display: "primary")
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
      XCTAssertEqual(appOverride.shortTitle, L("App rules"))
      XCTAssertTrue(
        NowPlayingBar.displayName(controller.nowPlaying, controller: controller)
          .hasSuffix("· \(L("App rules"))"))

      panel.automations.setStatus(on: "primary", next: nil, focused: true, activeOverride: .focus)
      XCTAssertEqual(NowPlayingAutomation(controller: controller)?.shortTitle, L("Focus"))
      panel.automations.setStatus(on: "primary", next: nil, focused: false, activeOverride: .battery)
      XCTAssertEqual(NowPlayingAutomation(controller: controller)?.shortTitle, L("Battery"))
    }
  }

  func testNowPlayingAutomationUsesValidSymbolsAndIgnoresMirroredOrDisabledDisplays() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      let symbols = [
        "moon.fill", "app.badge", "battery.25",
        "menubar.dock.rectangle", "calendar.badge.clock", "circle.lefthalf.filled",
      ]
      XCTAssertTrue(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })

      try await controller.setAutomationMode(.appearance, display: "primary")
      XCTAssertEqual(NowPlayingAutomation(controller: controller)?.shortTitle, L("Follow system appearance"))

      panel.store.settingsSnapshot.displays[0].mode = .mirror
      XCTAssertNil(NowPlayingAutomation(controller: controller))
      panel.store.settingsSnapshot.displays[0].mode = .standalone
      panel.store.settingsSnapshot.displays[0].enabled = false
      XCTAssertNil(NowPlayingAutomation(controller: controller))
    }
  }
}
