import Foundation

/// What the Playlists page remembers: the playlist on show, and the one being renamed or deleted.
@MainActor
@Observable
final class PlaylistsModel {
  @ObservationIgnored unowned let controller: PanelController
  /// The playlist chosen in the page's list; `shown` falls back when it is gone.
  var selectedID: String?
  /// The playlist whose title is a text field, and what the field holds.
  private(set) var renamingID: String?
  var nameDraft = ""
  /// The playlist whose trash button was pressed and asks once more.
  private(set) var deletingID: String?

  init(controller: PanelController) { self.controller = controller }

  var shown: PlaylistPlanRow? {
    let plans = controller.playlistPlanRows
    return plans.first { $0.id == selectedID } ?? plans.first
  }

  /// Opens a playlist. A name still being typed for another one is saved.
  func show(_ id: String) {
    if let renamingID, renamingID != id { commitName(of: renamingID) }
    deletingID = nil
    selectedID = id
  }

  /// A Settings result points at one specific saved plan. Leave the search and its scope
  /// in place for the return trip. A removed plan cannot redirect this action to the first row.
  @discardableResult
  func openEditor(_ id: String) -> Task<Void, Never> {
    controller.launch(PanelActionCoordinator.key("navigate"), policy: .latestWins) { [controller] in
      guard controller.playlists.plan(id: id) != nil else { throw LibraryOrganizationError.missingPlan }
      self.show(id)
      try await controller.navigate(.playlists)
    }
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

  /// The trash button: opens the playlist and asks once more beside its title.
  func askToDelete(_ id: String) {
    show(id)
    commitName(of: id)
    deletingID = id
  }

  func cancelDelete() { deletingID = nil }

  /// Deletes the playlist its trash button asked about.
  @discardableResult
  func confirmDelete(_ id: String) -> Task<Void, Never>? {
    guard deletingID == id else { return nil }
    deletingID = nil
    return controller.launch(PanelActionCoordinator.key("playlistPlanDelete", id: id)) { [controller] in
      try await controller.deletePlaylistPlan(id)
    }
  }
}
