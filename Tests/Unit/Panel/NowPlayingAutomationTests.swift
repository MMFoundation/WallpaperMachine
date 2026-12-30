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

  func testDisplaySummarySeparatesMaskedSchedulesFromPlaylistHoldsAndDoesNotPickOrSchedule() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      panel.store.appSnapshot.playbackState = .playing
      let target = WallpaperAutomationTarget(kind: .wallpaper, id: "sunset")
      panel.store.librarySnapshot.wallpapers = [OrganizationFixtures.wallpaper("sunset", title: "Sunset")]
      try panel.automations.update("primary") {
        $0.mode = .schedule
        $0.rules = [.init(minute: 720, target: target)]
      }
      let date = Date().addingTimeInterval(3600)
      let next = WallpaperAutomationOccurrence(key: "evening", date: date, target: target)
      panel.automations.setStatus(on: "primary", next: next, focused: true)
      panel.playlists.update("primary") {
        $0.mode = .rotate
        $0.order = .shuffle
        $0.trigger = .unlock
      }
      panel.playlists.recordPick("sunset", on: "primary", candidates: ["sunset", "second"])
      let rounds = panel.playlists.recent
      let revisions = panel.playlists.revisions
      let before = panel.playlists.nextChange
      for _ in 0..<4 {
        let change = controller.wallpaperChangeStatus(for: "primary")
        XCTAssertTrue(change.sourceLabel?.contains(L("Focus")) == true)
        XCTAssertTrue(change.maskedScheduleLabel?.contains("Sunset") == true)
        XCTAssertEqual(change.nextLabel, L("Changes when you unlock the Mac, while wallpapers are playing."))
      }
      XCTAssertEqual(panel.playlists.recent, rounds)
      XCTAssertEqual(panel.playlists.revisions, revisions)
      XCTAssertEqual(panel.playlists.nextChange, before)
      panel.playlists.setHold(.userPaused, on: "primary")
      let held = controller.wallpaperChangeStatus(for: "primary")
      XCTAssertEqual(held.hold, .userPaused)
      XCTAssertEqual(held.holdLabel, L("Playlist paused"))
      XCTAssertEqual(held.nextLabel, L("Rechecks the wallpaper when Focus ends."))
      XCTAssertEqual(controller.playlistState(for: "primary").nextNote, L("Playlist paused"))
      panel.automations.setStatus(on: "primary", next: next, focused: false, selection: .init(desktopPinned: true))
      let pinned = controller.wallpaperChangeStatus(for: "primary")
      XCTAssertTrue(pinned.maskedScheduleLabel?.contains("Sunset") == true)
      XCTAssertEqual(pinned.nextLabel, L("Different wallpaper for each desktop"))
      panel.automations.setStatus(on: "primary", next: next, focused: false)
      XCTAssertTrue(controller.wallpaperChangeStatus(for: "primary").nextLabel?.contains("Sunset") == true)
      panel.playlists.setHold(.removedWallpaper, on: "primary")
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").holdLabel,
        L("This display’s wallpaper was removed, so its playlist waits until you choose a wallpaper or resume it."))
      panel.store.appSnapshot.allHeldWallpaperIds = ["sunset"]
      XCTAssertTrue(controller.wallpaperChangeStatus(for: "primary").nextLabel?.contains(L("Unavailable")) == true)
      panel.automations.markHandled("manual", on: "primary", manual: true)
      XCTAssertFalse(controller.wallpaperChangeStatus(for: "primary").sourceLabel?.contains(L("Time schedule")) == true)
      panel.automations.setStatus(on: "primary", next: next, focused: false, selection: .init(waitingForDesktop: true))
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, L("Waiting for desktop information."))
      XCTAssertNil(controller.wallpaperChangeStatus(for: "primary").maskedScheduleLabel)
      panel.store.settingsSnapshot.displays[0].mode = .mirror
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary"), WallpaperChangeStatus())
    }
  }

  func testDisplaySummaryUsesTheEarlierTriggerAndKeepsAnOverdueOrVideoWaitHonest() async throws {
    try await withPanel { panel in
      panel.configureDisplays()
      let controller = panel.controller
      panel.store.appSnapshot.playbackState = .playing
      panel.playlists.update("primary") { $0.mode = .rotate }
      let target = WallpaperAutomationTarget(kind: .wallpaper, id: "rain")
      panel.store.librarySnapshot.wallpapers = [OrganizationFixtures.wallpaper("rain", title: "Rain")]
      let now = Date()
      let event = WallpaperAutomationOccurrence(key: "rain", date: now.addingTimeInterval(3600), target: target)
      panel.automations.setStatus(on: "primary", next: event, focused: false)
      panel.playlists.schedule("primary", at: now.addingTimeInterval(7200))
      XCTAssertTrue(controller.wallpaperChangeStatus(for: "primary").nextLabel?.contains("Rain") == true)
      panel.playlists.schedule("primary", at: now.addingTimeInterval(120))
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, controller.playlistState(for: "primary").nextNote)
      panel.store.displayPresentation.global = .suspended
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, L("Waiting for playback to resume."))
      panel.store.displayPresentation.screenTime = true
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, controller.playlistState(for: "primary").nextNote)
      panel.store.displayPresentation = .init()
      panel.playlists.setSleepTimer(until: now.addingTimeInterval(60))
      let sleepTime = PlaylistState.changeTime(now.addingTimeInterval(60), locale: PanelLocale.shared.locale)
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, L("Sleep timer pauses playback at \(sleepTime)."))
      panel.playlists.setSleepTimer(until: nil)
      panel.playlists.schedule("primary", at: now.addingTimeInterval(-60))
      panel.playlists.setAvailability(.changedOutOfSight, on: "primary")
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, L("Rotation resumes when this display is visible."))
      panel.playlists.setAvailability(nil, on: "primary")
      panel.playlists.setClipWait(now.addingTimeInterval(1800), on: "primary")
      let wait = controller.playlistState(for: "primary").nextNote
      XCTAssertTrue(controller.wallpaperChangeStatus(for: "primary").nextLabel?.contains(wait) == true)
      panel.store.appSnapshot.playbackState = .paused
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").nextLabel, L("Waiting for playback to resume."))
      panel.automations.markHandled("retry", on: "primary", error: "Failed")
      XCTAssertEqual(controller.wallpaperChangeStatus(for: "primary").retryKey, "retry")
      XCTAssertNil(controller.wallpaperChangeStatus(for: "secondary").retryKey)
    }
  }
}
