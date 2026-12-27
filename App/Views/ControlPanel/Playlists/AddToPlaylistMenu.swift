import SwiftUI

/// The playlists `wallpapers` can be put in, as menu items: each one with chosen wallpapers, ticked
/// when it holds them all (choosing it then takes them out), and New playlist….
struct AddToPlaylistItems: View {
  let wallpapers: [String]

  @Environment(PanelController.self) private var controller

  var body: some View {
    let plans = controller.playlistPlanRows.filter(\.holdsChosenWallpapers)
    ForEach(plans) { plan in
      let key = PanelActionCoordinator.key("playlistMember", id: plan.id)
      Toggle(
        isOn: Binding(
          get: { Set(wallpapers).isSubset(of: plan.playlist.wallpaperIDs) },
          set: { adds in
            controller.launch(key) {
              var count = wallpapers.count
              if adds {
                count = try await controller.addToPlaylist(plan.id, wallpapers: wallpapers)
              } else {
                try await controller.removeFromPlaylist(plan.id, wallpapers: wallpapers)
              }
              controller.library.announceMembership(count: count, added: adds, name: plan.name)
            }
          })
      ) {
        Text(verbatim: plan.name)
      }
      .disabled(controller.isBusy(key))
    }
    if !plans.isEmpty { Divider() }
    Button {
      controller.playlistsPage.create(with: wallpapers)
    } label: {
      Label("New playlist…", systemImage: "plus")
    }
  }
}
