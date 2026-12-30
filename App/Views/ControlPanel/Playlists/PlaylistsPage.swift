import SwiftUI
import UniformTypeIdentifiers

/// The Playlists page: every playlist along the leading edge, and beside it the one on show with the
/// displays it plays on, its wallpapers and when it changes. A change here reaches every display that
/// plays it. Automatic rules stay in Settings › Displays.
struct PlaylistsPage: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let shown = controller.playlistsPage.shown
    // Like Settings, the page asks for no width of its own (`SettingsDetail`).
    GeometryReader { proxy in
      HStack(spacing: 0) {
        PlaylistsList(shownID: shown?.id)
        Rectangle().fill(theme.surface.line.color).frame(width: 0.5)
        Group {
          if let shown {
            PlaylistEditor(plan: shown).id(shown.id)
          } else {
            PanelEmptyState(
              "No playlists yet", systemImage: "list.bullet",
              description: "Make a playlist to change wallpapers on their own, on any display.")
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .background(theme.surfaceFill(reduceTransparency: reduceTransparency))
  }
}

/// The playlists, each with the displays it plays on.
private struct PlaylistsList: View {
  let shownID: String?

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let model = controller.playlistsPage
    let displays = controller.targetDisplays
    VStack(alignment: .leading, spacing: 0) {
      List(selection: Binding(get: { shownID }, set: { if let id = $0 { model.show(id) } })) {
        ForEach(controller.playlistPlanRows) { plan in
          let playing = displays.filter { controller.isPlaying(plan.id, on: $0.id) }
            .map { $0.shortLabel(among: displays) }.formatted(.list(type: .and).locale(PanelLocale.shared.locale))
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: plan.name).lineLimit(1)
            if !playing.isEmpty {
              Label { Text(verbatim: playing) } icon: { Image(systemName: "display") }
                .font(.panel(.caption))
                .foregroundStyle(theme.surface.muted.color)
                .lineLimit(1)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .contextMenu { Button("Rename…") { model.beginRename(plan.id) } }
          // For VoiceOver, which does not open a context menu.
          .accessibilityElement(children: .combine)
          .accessibilityAction(named: Text("Rename…")) { model.beginRename(plan.id) }
          .accessibilityAction(named: Text("Delete…")) { model.askToDelete(plan.id) }
          .accessibilityIdentifier("playlist-\(plan.id)")
          .tag(plan.id)
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)
      .accessibilityLabel(Text("Playlists"))
      Button {
        model.create()
      } label: {
        Label("New playlist…", systemImage: "plus")
      }
      .buttonStyle(.panelSecondary)
      .disabled(controller.isBusy(PanelActionCoordinator.key("playlistCreate")))
      .padding(12)
      .accessibilityIdentifier("playlist-new")
    }
    .frame(width: SettingsSectionList.width)
  }
}

/// The trash button of a playlist or of a wallpaper in it. Once pressed it asks in its own place, as a
/// widget's row does: Cancel keeps it, the other button takes it away.
private struct PlaylistTrashButton: View {
  let id: String
  /// "Remove" or "Delete", and the same with what it takes away, for VoiceOver.
  let verb: String
  let label: String
  let isAsking: Bool
  let ask: () -> Void
  let cancel: () -> Void
  let confirm: () -> Void

  var body: some View {
    if isAsking {
      HStack(spacing: 6) {
        Button("Cancel", action: cancel)
          .accessibilityIdentifier("playlist-remove-cancel-\(id)")
        Button(role: .destructive, action: confirm) { Text(verbatim: verb) }
          .accessibilityLabel(Text(verbatim: label))
          .accessibilityIdentifier("playlist-remove-confirm-\(id)")
      }
      .buttonStyle(.panelSecondary(size: .small))
      .fixedSize()
    } else {
      PlaylistIconButton(symbol: "trash", help: verb, label: label, action: ask)
        .accessibilityIdentifier("playlist-remove-\(id)")
    }
  }
}

private struct PlaylistIconButton: View {
  let symbol: String
  let help: String
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.panel(.proportional(to: 26, ratio: 12 / 26, weight: .medium)))
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
    }
    .buttonStyle(DisplaysIconButtonStyle())
    .help(help)
    .accessibilityLabel(Text(verbatim: label))
  }
}

private struct PlaylistEditor: View {
  let plan: PlaylistPlanRow

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @FocusState private var nameFocused: Bool

  var body: some View {
    let playlist = plan.playlist
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 4) {
          header
          if plan.displayCount > 1 {
            Text("Changes to this playlist apply on all \(plan.displayCount) displays.")
              .font(.panel(.callout))
              .foregroundStyle(theme.surface.muted.color)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("playlist-shared-scope")
          }
          if controller.playlistsPage.deletingID == plan.id, plan.displayCount > 0 {
            Text("Delete “\(plan.name)”? It stops on the displays playing it, and their wallpaper stays.")
              .font(.panel(.caption))
              .foregroundStyle(theme.surface.muted.color)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("playlist-delete-note")
          }
        }
        PanelCard { type(playlist) }
        section("Displays") { displays }
        if playlist.mode == .dayNight {
          PanelCard {
            PlaylistDayNightRows(target: target, playlist: playlist, off: false, forced: true)
          }
        } else {
          section("Wallpapers") { contents(playlist) }
          section("Schedule") { timing(playlist) }
        }
      }
      .padding(20)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity)
      // A click beside the controls ends the renaming, which saves the name.
      .background { Color.clear.contentShape(Rectangle()).onTapGesture { nameFocused = false } }
    }
    .onDisappear { controller.playlistsPage.commitName(of: plan.id) }
  }

  private var target: PlaylistEditTarget {
    .plan(plan.id, title: plan.name, controller: controller)
  }

  // MARK: Name

  private var header: some View {
    let model = controller.playlistsPage
    return HStack(spacing: 8) {
      if model.renamingID == plan.id {
        TextField(L("Playlist name"), text: Binding(get: { model.nameDraft }, set: { model.nameDraft = $0 }))
          .textFieldStyle(.roundedBorder)
          .font(.panel(.pageTitle))
          .focused($nameFocused)
          .onAppear { nameFocused = true }
          .onSubmit { model.commitName(of: plan.id) }
          .onChange(of: nameFocused) { _, focused in if !focused { model.commitName(of: plan.id) } }
          .onExitCommand { model.cancelRename() }
          .accessibilityIdentifier("playlist-name")
      } else {
        Text(verbatim: plan.name)
          .font(.panel(.pageTitle))
          .lineLimit(1)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("playlist-title")
        Spacer(minLength: 8)
        if model.deletingID != plan.id {
          PlaylistIconButton(symbol: "pencil", help: L("Rename…"), label: L("Rename…")) { model.beginRename(plan.id) }
            .accessibilityIdentifier("playlist-rename")
        }
        PlaylistTrashButton(
          id: plan.id, verb: L("Delete"), label: L("Delete “\(plan.name)”?"), isAsking: model.deletingID == plan.id,
          ask: { model.askToDelete(plan.id) }, cancel: { model.cancelDelete() },
          confirm: { model.confirmDelete(plan.id) })
      }
    }
  }

  // MARK: Type

  private func type(_ playlist: DisplayPlaylist) -> some View {
    let rotates = playlist.mode != .dayNight
    return PlaylistRow(
      title: L("Type"),
      note: L("Rotate through several wallpapers, or show one by day and another by night.")
    ) {
      DisplaysTitleMenu(
        selection: choice(playlist.mode, "mode") { .mode($0) },
        title: rotates ? L("Wallpaper rotation") : L("Day and night")
      ) {
        Text("Wallpaper rotation").tag(PlaylistMode.rotate)
        Text("Day and night").tag(PlaylistMode.dayNight)
      }
      .accessibilityLabel(Text("Type"))
      .accessibilityIdentifier("playlist-type")
    }
  }

  // MARK: Displays

  @ViewBuilder private var displays: some View {
    let all = controller.targetDisplays
    ForEach(all) { display in
      let plays = controller.isPlaying(plan.id, on: display.id)
      let key = PanelActionCoordinator.key("playlistPlay", id: display.id)
      let name = display.shortLabel(among: all)
      let note = plays ? nextChange(on: display.id) : playing(on: display)
      PlaylistRow(title: name, note: note) {
        Toggle(
          noLabel,
          isOn: Binding(
            get: { plays },
            set: { play in
              controller.launch(key) {
                if play {
                  try await controller.applyPlaylistPlan(plan.id, display: display.id)
                } else {
                  try await controller.editPlaylist(.mode(.off), display: display.id)
                }
              }
            })
        )
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(!display.isSelectable || controller.isStoreBusy || controller.isBusy(key))
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityIdentifier("playlist-display-\(display.id)")
      }
    }
  }

  private func nextChange(on display: String) -> String? {
    let status = controller.wallpaperChangeStatus(for: display)
    return status.holdLabel ?? status.nextLabel
  }

  /// What the display plays instead, which turning this playlist on replaces.
  private func playing(on display: TargetDisplayOption) -> String? {
    let state = controller.playlistState(for: display.id, includingCandidateCount: false)
    guard state.playlist.mode != .off else { return nil }
    if let other = controller.playlistPlanRows.first(where: { $0.id == state.playlist.planID }) { return other.name }
    return state.playlist.mode == .dayNight ? L("Day and night") : state.sourceTitle(collections: controller.collectionRows)
  }

  // MARK: Contents

  @ViewBuilder private func contents(_ playlist: DisplayPlaylist) -> some View {
    let collections = controller.collectionRows
    let source = PlaylistSourceChoice.current(for: playlist) { id in collections.contains { $0.id == id } }
    PlaylistRow(title: L("Source")) {
      DisplaysTitleMenu(
        selection: Binding(
          get: { source },
          set: { if let edit = $0.edit { send(edit, "source") } }),
        title: title(of: source, in: collections)
      ) {
        Text("Chosen wallpapers").tag(PlaylistSourceChoice.list)
        Text("All wallpapers").tag(PlaylistSourceChoice.all)
        Text("Favorites").tag(PlaylistSourceChoice.favorites)
        Text("Smart playlist").tag(PlaylistSourceChoice.smart)
        if !collections.isEmpty {
          Section("Collections") {
            ForEach(collections) { Text(verbatim: $0.name).tag(PlaylistSourceChoice.collection(id: $0.id)) }
          }
        }
        if source == .missingCollection {
          Text("A collection that no longer exists").tag(PlaylistSourceChoice.missingCollection)
        }
      }
      .accessibilityLabel(Text("Source"))
    }
    if source == .smart {
      PlaylistSmartRows(target: target, query: playlist.effectiveSmartQuery, off: false, forced: true)
      PlaylistRow(title: matches(playlist)) { EmptyView() }
    }
    PlaylistRow(title: L("Order")) {
      DisplaysTitleMenu(
        selection: choice(playlist.order, "order") { .order($0) },
        title: playlist.order == .shuffle ? L("Shuffle") : L("In order"), width: 140
      ) {
        Text("In order").tag(PlaylistOrder.sequential)
        Text("Shuffle").tag(PlaylistOrder.shuffle)
      }
      .accessibilityLabel(Text("Order"))
    }
    if playlist.order == .shuffle {
      toggle(
        L("Prefer higher-rated wallpapers"),
        isOn: choice(playlist.preferHigherRated, "rated") { .preferHigherRated($0) })
    }
    if source == .list { chosen(playlist) }
  }

  private func title(of source: PlaylistSourceChoice, in collections: [CollectionRow]) -> String {
    switch source {
    case .list: L("Chosen wallpapers")
    case .all: L("All wallpapers")
    case .favorites: L("Favorites")
    case .smart: L("Smart playlist")
    case .collection(let id): collections.first { $0.id == id }?.name ?? L("A collection that no longer exists")
    case .missingCollection: L("A collection that no longer exists")
    }
  }

  private func matches(_ playlist: DisplayPlaylist) -> String {
    PlaylistState.membershipNote(controller.smartCandidateCount(for: playlist))
  }

  /// The chosen wallpapers the library still has, in playing order.
  @ViewBuilder private func chosen(_ playlist: DisplayPlaylist) -> some View {
    let ids = playlist.wallpaperIDs
    let rows = ids.compactMap { controller.libraryRow(id: $0) }
    if !rows.isEmpty { PlaylistWallpapers(plan: plan, rows: rows) }
    PlaylistRow(title: rows.isEmpty ? L("No wallpapers yet") : "") {
      if controller.libraryRows.isEmpty {
        Button("Open Library") { controller.shell.open(.wallpaper) }.buttonStyle(.panelSecondary(size: .small))
      } else {
        PlaylistAddButton(plan: plan)
      }
    }
  }

  // MARK: Timing

  @ViewBuilder private func timing(_ playlist: DisplayPlaylist) -> some View {
    PlaylistIntervalRows(target: target, playlist: playlist, off: false, forced: true)
    if playlist.trigger == .interval {
      toggle(
        L("Play videos to the end"),
        note: L("If a video is playing when it’s time to change, the wallpaper changes when the video ends, or after an hour at most."),
        isOn: choice(playlist.waitsForClipEnd, "clipEnd") { .waitsForClipEnd($0) })
    }
    PlaylistRow(
      title: L("Skip recently shown"),
      note: L("Leaves out wallpapers shown within this period. If all of them were shown recently, any can play.")
    ) {
      DisplaysTitleMenu(
        selection: choice(playlist.skipRecentDays, "skipRecent") { .skipRecentDays($0) },
        title: SkipRecentChoice.title(days: playlist.skipRecentDays), width: 140
      ) {
        ForEach(SkipRecentChoice.presets, id: \.self) { Text(verbatim: SkipRecentChoice.title(days: $0)).tag($0) }
      }
      .accessibilityLabel(Text("Skip recently shown"))
    }
  }

  // MARK: Parts

  private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.panel(.sectionHeader)).accessibilityAddTraits(.isHeader)
      PanelCard(content: rows)
    }
  }

  private func toggle(_ title: String, note: String? = nil, isOn: Binding<Bool>) -> some View {
    PlaylistRow(title: title, note: note) {
      Toggle(noLabel, isOn: isOn)
        .toggleStyle(.switch).labelsHidden().accessibilityLabel(Text(verbatim: title))
    }
  }

  private func choice<Value: Equatable>(
    _ current: Value, _ detail: String, edit: @escaping (Value) -> PlaylistEdit
  ) -> Binding<Value> {
    Binding(get: { current }, set: { if $0 != current { send(edit($0), detail) } })
  }

  private func send(_ edit: PlaylistEdit, _ detail: String) {
    let target = target
    controller.launch(PanelActionCoordinator.key("playlistSetting", id: plan.id, detail: detail), policy: .latestWins) {
      try await target.edit(edit)
    }
  }
}

/// Opens the covers of the wallpapers the playlist does not hold yet, to tick and add at its end.
private struct PlaylistAddButton: View {
  let plan: PlaylistPlanRow

  @Environment(PanelController.self) private var controller
  @State private var showsChooser = false

  var body: some View {
    let held = Set(plan.playlist.wallpaperIDs)
    let choices = controller.automationTargets.wallpapers.filter { !held.contains($0.target.id) }
    Button("Add wallpapers…") { showsChooser = true }
      .buttonStyle(.panelSecondary(size: .small))
      .disabled(choices.isEmpty)
      .accessibilityIdentifier("playlist-add")
      .popover(isPresented: $showsChooser, arrowEdge: .bottom) {
        WallpaperThumbnailChooser(
          title: L("Add to playlist"), wallpapers: choices, selected: nil, onAdd: add,
          onDismiss: { showsChooser = false }
        )
        .panelPresentationLocale()
      }
  }

  private func add(_ ids: [String]) {
    controller.launch(PanelActionCoordinator.key("playlistMember", id: plan.id), policy: .latestWins) {
      let count = try await controller.addToPlaylist(plan.id, wallpapers: ids)
      controller.library.announceMembership(count: count, added: true, name: plan.name)
    }
  }
}

/// The chosen wallpapers the library still has. In order, a row is dragged to another place, by its
/// handle or anywhere else on it; the right-click menu moves it by a place. Shuffled, the order says
/// nothing, so there is no handle. Delete asks for confirmation like the trash button.
private struct PlaylistWallpapers: View {
  static let rowHeight: CGFloat = 44

  let plan: PlaylistPlanRow
  let rows: [LibraryRow]

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @FocusState private var isFocused: Bool
  @State private var selectedID: String?
  /// The wallpaper whose trash button was pressed and asks once more, as a widget's row does.
  @State private var removingID: String?
  /// Where a dragged row would land: above the row of this number, or after the last one.
  @State private var gap: Int?

  private var isOrdered: Bool { plan.playlist.order == .sequential }

  var body: some View {
    LazyVStack(spacing: 0) {
      ForEach(rows) { row in
        if isOrdered {
          wallpaper(row).draggable(
            PlaylistDrag(plan: plan.id, id: row.id, expected: plan.playlist.wallpaperIDs)
          ) {
            face(row).padding(.horizontal, 12).frame(width: 260, height: Self.rowHeight, alignment: .leading)
          }
        } else {
          wallpaper(row)
        }
      }
    }
    .overlay(alignment: .top) {
      if let gap {
        Capsule().fill(theme.accent.accent.color).frame(height: 2).padding(.horizontal, 8)
          .offset(y: CGFloat(gap) * Self.rowHeight - 1)
          .allowsHitTesting(false)
      }
    }
    .onDrop(of: isOrdered ? [.data] : [], delegate: PlaylistDrop(count: rows.count, gap: $gap, move: move))
    .focusable()
    .focused($isFocused)
    .focusEffectDisabled()
    .onKeyPress(.upArrow) { select(by: -1) }
    .onKeyPress(.downArrow) { select(by: 1) }
    .onKeyPress(keys: KeyEquivalent.deleteKeys, phases: .down) { press in
      guard press.modifiers.isDisjoint(with: [.command, .option, .control]),
        let selectedID, rows.contains(where: { $0.id == selectedID }) else { return .ignored }
      removingID = selectedID
      return .handled
    }
    .onKeyPress(.return, phases: .down) { _ in
      guard let removingID, removingID == selectedID,
        let selected = rows.first(where: { $0.id == removingID }) else { return .ignored }
      self.removingID = nil
      remove(selected)
      return .handled
    }
    .onKeyPress(.escape) {
      guard removingID != nil else { return .ignored }
      removingID = nil
      return .handled
    }
    .onChange(of: selectedID) { removingID = nil }
    .accessibilityElement(children: .contain)
  }

  private func wallpaper(_ row: LibraryRow) -> some View {
    let isSelected = isFocused && selectedID == row.id
    return HStack(spacing: 10) {
      if isOrdered {
        Image(systemName: "line.3.horizontal")
          .font(.panel(.caption))
          .foregroundStyle(theme.surface.faint.color)
          .help(L("Drag to reorder"))
          .accessibilityHidden(true)
      }
      face(row).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityActions {
          if isOrdered {
            Button("Move up") { step(row, by: -1) }
            Button("Move down") { step(row, by: 1) }
          }
        }
        .accessibilityIdentifier("playlist-wallpaper-\(row.id)")
      removal(row)
    }
    .padding(.horizontal, 12)
    .frame(height: Self.rowHeight)
    .background(isSelected ? theme.surface.selected.color : .clear)
    .contentShape(Rectangle())
    .onTapGesture {
      selectedID = row.id
      isFocused = true
    }
    .contextMenu {
      if isOrdered {
        Button("Move up") { step(row, by: -1) }.disabled(stepped(row, by: -1) == nil)
        Button("Move down") { step(row, by: 1) }.disabled(stepped(row, by: 1) == nil)
      }
    }
    .accessibilityElement(children: .contain)
  }

  private func removal(_ row: LibraryRow) -> some View {
    PlaylistTrashButton(
      id: row.id, verb: L("Remove"), label: L("Remove \(row.title) from playlist"), isAsking: removingID == row.id,
      ask: { removingID = row.id }, cancel: { removingID = nil },
      confirm: {
        removingID = nil
        remove(row)
      })
  }

  private func face(_ row: LibraryRow) -> some View {
    HStack(spacing: 10) {
      PanelImage(source: row.coverSource, pointSize: 56)
        .frame(width: 56, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
      Text(verbatim: row.title).font(.panel(.body)).lineLimit(1)
    }
  }

  private func select(by step: Int) -> KeyPress.Result {
    let index = rows.firstIndex { $0.id == selectedID }.map { $0 + step } ?? 0
    guard rows.indices.contains(index) else { return .ignored }
    selectedID = rows[index].id
    return .handled
  }

  private func remove(_ row: LibraryRow) {
    if let index = rows.firstIndex(where: { $0.id == row.id }), selectedID == row.id {
      selectedID = (rows.dropFirst(index + 1).first ?? rows.prefix(index).last)?.id
    }
    controller.launch(PanelActionCoordinator.key("playlistMember", id: plan.id, detail: row.id)) {
      try await controller.removeFromPlaylist(plan.id, wallpapers: [row.id])
    }
  }

  private func stepped(_ row: LibraryRow, by step: Int) -> [String]? {
    PlaylistOrdering.moved(row.id, by: step, in: plan.playlist.wallpaperIDs, installed: Set(rows.map(\.id)))
  }

  private func step(_ row: LibraryRow, by step: Int) {
    if let order = stepped(row, by: step) { reorder(to: order, expected: plan.playlist.wallpaperIDs) }
  }

  private func move(_ drop: PlaylistDrag, to gap: Int) {
    guard drop.plan == plan.id, let last = rows.last else { return }
    let isLast = gap >= rows.count
    let order = PlaylistOrdering.reordered(
      drop.expected, moving: drop.id, relativeTo: isLast ? last.id : rows[gap].id, after: isLast)
    reorder(to: order, expected: drop.expected)
  }

  private func reorder(to order: [String], expected: [String]) {
    guard order != expected else { return }
    controller.launch(PanelActionCoordinator.key("playlistReorder", id: plan.id)) {
      try await controller.reorderPlaylist(plan.id, to: order, expected: expected)
    }
  }
}

/// What a dragged row carries. `expected` is the order it was picked up from, so a playlist that
/// changed meanwhile refuses the drop.
private struct PlaylistDrag: Codable, Transferable {
  let plan: String
  let id: String
  let expected: [String]

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .data, encoder: JSONEncoder(), decoder: JSONDecoder())
  }
}

/// Follows a dragged row over the list and reports the gap it was let go in.
private struct PlaylistDrop: DropDelegate {
  let count: Int
  @Binding var gap: Int?
  let move: @MainActor (PlaylistDrag, Int) -> Void

  private func gap(at info: DropInfo) -> Int {
    min(count, max(0, Int((info.location.y / PlaylistWallpapers.rowHeight).rounded())))
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    gap = gap(at: info)
    return DropProposal(operation: .move)
  }

  func dropExited(info: DropInfo) { gap = nil }

  func performDrop(info: DropInfo) -> Bool {
    let target = gap(at: info)
    gap = nil
    guard let provider = info.itemProviders(for: [.data]).first else { return false }
    _ = provider.loadTransferable(type: PlaylistDrag.self) { [move] result in
      guard case .success(let drop) = result else { return }
      Task { @MainActor in move(drop, target) }
    }
    return true
  }
}

/// A row of the editor: a title, a quiet line under it, and a control.
private struct PlaylistRow<Control: View>: View {
  let title: String
  var note: String?
  @ViewBuilder var control: Control

  @Environment(\.panelTheme) private var theme

  var body: some View {
    DisplaysRowLayout(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(.panel(.body))
        if let note {
          Text(verbatim: note).font(.panel(.caption)).foregroundStyle(theme.surface.muted.color)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      // The adaptive row always measures two cells, including read-only membership notes.
      ZStack { control }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(minHeight: 36)
  }
}
