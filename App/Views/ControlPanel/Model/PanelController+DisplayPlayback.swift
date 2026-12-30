import Foundation

extension PanelController {
  func displayPlayback(for displayID: String) -> DisplayPlayback {
    let mirror = store.settingsSnapshot.displays.contains { $0.displayId == displayID && $0.mode == .mirror }
    return store.displayPlayback(for: displayID, titles: mirror ? displayTitles.resolved() : nil)
  }

  /// A popover may outlive its display or a failed page. Never retry the
  /// wallpaper now occupying a slot on behalf of its previous owner.
  func recoverPlayback(_ state: DisplayPlayback) async throws {
    guard let recovery = state.recovery, displayPlayback(for: state.displayID) == state else {
      throw WallpaperDisplayLayoutError.changed
    }
    switch recovery {
    case .displays:
      try await openSettings(.displays)
    case .playback:
      try await openSettings(.playback)
    case .refresh, .release, .retryWeb, .retryScene:
      try await run(.direct) { try await store.recoverDisplayPlayback(state) }
    }
  }
}
