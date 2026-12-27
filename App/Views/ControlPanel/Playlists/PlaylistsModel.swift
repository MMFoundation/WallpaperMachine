import Foundation

/// What the Playlists page remembers: the playlist on show and the one being renamed.
@MainActor
@Observable
final class PlaylistsModel {
  @ObservationIgnored unowned let controller: PanelController
  /// The playlist chosen in the page's list; `shown` falls back when it is gone.
  var selectedID: String?
  /// The playlist whose title is a text field, and what the field holds.
  private(set) var renamingID: String?
  var nameDraft = ""

  init(controller: PanelController) { self.controller = controller }

  var shown: PlaylistPlanRow? {
    let plans = controller.playlistPlanRows
    return plans.first { $0.id == selectedID } ?? plans.first
  }

  /// Opens a playlist. A name still being typed for another one is saved.
  func show(_ id: String) {
    if let renamingID, renamingID != id { commitName(of: renamingID) }
    selectedID = id
  }

  /// Rename…: the title becomes a text field with the current name.
  func beginRename(_ id: String) {
    guard let plan = controller.playlistPlanRows.first(where: { $0.id == id }) else { return }
    show(id)
    nameDraft = plan.name
    renamingID = id
  }

  func cancelRename() { renamingID = nil }

  /// Makes a playlist of `wallpapers` and opens the page on it, ready to be named.
  @discardableResult
  func create(with wallpapers: [String] = []) -> Task<Void, Never>? {
    controller.launch(PanelActionCoordinator.key("playlistCreate")) { [controller] in
      let id = try await controller.createPlaylist(with: wallpapers)
      self.beginRename(id)
      try await controller.navigate(.playlists)
    }
  }

  /// Saves the name typed for `id`, if it is the one being renamed. An empty one puts the saved name back.
  @discardableResult
  func commitName(of id: String) -> Task<Void, Never>? {
    guard renamingID == id else { return nil }
    renamingID = nil
    let name = nameDraft
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return controller.launch(PanelActionCoordinator.key("playlistPlanRename", id: id), policy: .latestWins) {
      [controller] in
      // Deleted while its name was being typed: there is nothing left to name.
      guard controller.playlistPlanRows.contains(where: { $0.id == id && $0.name != name }) else { return }
      try await controller.renamePlaylistPlan(id, to: name)
    }
  }

  /// Delete…: asks first.
  @discardableResult
  func requestDelete(_ id: String) -> Task<Void, Never>? {
    guard let plan = controller.playlistPlanRows.first(where: { $0.id == id }) else { return nil }
    return controller.launch(PanelActionCoordinator.key("playlistPlanDelete", id: id)) { [controller] in
      let question = plan.displayCount > 0
        ? L("Delete “\(plan.name)”? It stops on the displays playing it, and their wallpaper stays.")
        : L("Delete “\(plan.name)”?")
      guard await controller.dialogs.confirm(question, detail: "", button: L("Delete")) else { return }
      if self.renamingID == id { self.cancelRename() }
      try await controller.deletePlaylistPlan(id)
    }
  }
}
