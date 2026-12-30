import Foundation

/// A saved playlist in the list of them, with how many displays play it now.
struct PlaylistPlanRow: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let playlist: DisplayPlaylist
  /// The displays that play it now.
  let displayCount: Int

  /// Whether wallpapers are put in it one by one, instead of coming from a view, rules or the time of day.
  var holdsChosenWallpapers: Bool { playlist.mode != .dayNight && playlist.source == .list }
}

extension PanelController {
  // MARK: Derived state

  /// `display`'s playlist and the scheduler's state beside it. A display nobody configured reads as
  /// the playlist every display starts with, which is off.
  func playlistState(for display: String, includingCandidateCount: Bool = true) -> PlaylistState {
    _ = revisions.playlists
    _ = revisions.collections
    let playlist = playlists.playlist(for: display)
    // The list's own ids are few; the library's are not, so the library is walked once and only
    // when there is a list to count.
    let listed = Set(playlist.wallpaperIDs)
    let listedCount =
      listed.isEmpty
      ? 0 : store.librarySnapshot.wallpapers.reduce(0) { listed.contains($1.id) ? $0 + 1 : $0 }
    let smartCount = playlist.source == .smart && includingCandidateCount ? smartCandidateCount(for: playlist) : nil
    return PlaylistState(
      display: display, playlist: playlist, nextChange: playlists.nextChange[display],
      clipWaitLimit: playlists.clipWaits[display], hold: playlists.holds[display],
      skipped: (playlists.skipped[display] ?? [:]).sorted { $0.key < $1.key }.map {
        PlaylistState.SkippedWallpaper(id: $0.key, message: $0.value.message, retryAfter: $0.value.retryAfter)
      },
      listedCount: listedCount,
      source: .current(for: playlist) { collections.collection(id: $0) != nil },
      smartCandidateCount: smartCount)
  }

  /// When the active one-shot sleep timer will pause playback, or nil when off.
  var sleepTimerEnd: Date? {
    _ = revisions.playlists
    return playlists.sleepTimerEnd
  }

  /// `sleepTimer`: arms a one-shot sleep timer for `minutes` (one of `PlaylistStore.sleepTimerPresets`),
  /// or cancels it when `minutes` is nil.
  func setSleepTimer(minutes: Int?) async throws {
    if let minutes, !PlaylistStore.sleepTimerPresets.contains(minutes) {
      throw InvalidControlValue()
    }
    try await run(.immediate) {
      playlists.setSleepTimer(minutes: minutes)
    }
  }

  /// Evaluates how many installed playable wallpapers currently match `playlist`'s Smart Query,
  /// strictly in memory (zero synchronous disk scans in views).
  func smartCandidateCount(for playlist: DisplayPlaylist) -> Int? {
    smartPlaylistMemberIDs(for: playlist)?.count
  }

  /// A nil list means the current manifest scan has yet to settle. Workshop-only tags
  /// remain searchable in the Library but never make a local Smart Playlist match.
  func smartPlaylistMemberIDs(for playlist: DisplayPlaylist) -> [String]? {
    _ = revisions.metadata
    _ = energyRatingsRevision
    let query = playlist.effectiveSmartQuery
    let held = store.allHeldWallpaperIDs
    let playable = store.librarySnapshot.wallpapers.filter { $0.supported && !held.contains($0.id) }
    let ids = playable.map(\.id)
    if query.needsManifestMetadata {
      _ = revisions.libraryMetrics
      _ = libraryRows
      guard libraryMetrics.isSettled(for: ids, revision: store.libraryRefreshRevision) else { return nil }
    }
    let ratings = store.wallpaperEnergyRatings
    var facts: [String: SmartWallpaperFacts] = [:]
    facts.reserveCapacity(playable.count)
    for entry in playable {
      facts[entry.id] = .local(
        id: entry.id, kind: entry.kind, query: query,
        manifestTags: libraryMetrics.measured[entry.id]?.tags,
        energy: ratings?.level(for: entry.id, kind: entry.kind))
    }
    var smartOnly = playlist
    smartOnly.source = .smart
    return PlaylistPlanner.members(
      for: smartOnly,
      library: ids,
      favorites: favoriteIDs,
      collectionIDs: [],
      metadata: metadata.entries,
      facts: facts
    )
  }

  /// The saved playlists, in the order they were saved.
  var playlistPlanRows: [PlaylistPlanRow] {
    _ = revisions.playlists
    let inUse = Dictionary(grouping: playlists.playlists.values.filter { $0.mode != .off }.compactMap(\.planID), by: { $0 })
    return playlists.plans.map {
      PlaylistPlanRow(id: $0.id, name: $0.name, playlist: $0.playlist, displayCount: inUse[$0.id]?.count ?? 0)
    }
  }

  /// Show this before any control that updates the shared plan. Pause, Resume and Stop
  /// apply only to the chosen display.
  func sharedPlaylistNotice(for display: String) -> String? {
    _ = revisions.playlists
    let list = playlists.playlist(for: display)
    guard list.mode != .off, let id = list.planID, let plan = playlists.plan(id: id) else { return nil }
    let count = playlists.playlists.values.reduce(0) { $0 + ($1.mode != .off && $1.planID == id ? 1 : 0) }
    return count > 1 ? L("Editing “\(plan.name)” changes it on all \(count) displays.") : nil
  }

  // MARK: Editing a playlist

  /// `playlistSetting`: one change to `display`'s playlist (the target display when none is named).
  ///
  /// Waits its turn in the command queue, with no slot: automatic wallpaper choices can change
  /// playlists too, and an edit made while one is in flight must not be overwritten by it, nor may
  /// two edits made in a row coalesce. Counts as a manual choice for the automatic selection. It changes
  /// the saved playlist the display played when it was made, not one the display has switched to since.
  func editPlaylist(_ edit: PlaylistEdit, display: String? = nil) async throws {
    if case .mode(.off) = edit {
      try await controlPlaylist(.stop, display: display)
      return
    }
    try validate(edit)
    let plan = linkedPlan(of: display ?? navigation.targetDisplayID)
    try await changePlaylist(display, editing: plan) { display in
      let current = playlists.playlist(for: display)
      guard let id = plan, let saved = playlists.plan(id: id)?.playlist,
        try !detaches(edit, from: id, saved: saved, on: current)
      else {
        var changed = current
        try apply(edit, to: &changed)
        playlists.update(display) { $0 = changed }
        return
      }
      try changePlan(id) { try apply(edit, to: &$0) }
      // Choosing what a stopped display does starts it again.
      if case .mode = edit, current.mode == .off, current.planID == id { try playlists.applyPlan(id, to: display) }
    }
  }

  /// Whether `edit` gives a stopped display settings of its own. It only remembers the playlist it last
  /// played, and says so nowhere, so what is chosen on it must not change that one where it still plays.
  private func detaches(
    _ edit: PlaylistEdit, from id: String, saved: DisplayPlaylist, on current: DisplayPlaylist
  ) throws -> Bool {
    guard current.mode == .off, current.planID == id,
      playlists.playlists.values.contains(where: { $0.planID == id && $0.mode != .off })
    else { return false }
    var edited = saved
    try apply(edit, to: &edited)
    return edited != saved
  }

  /// `playlistRemove`: the wallpaper leaves the list the display plays. It need not be installed.
  func removeFromPlaylist(_ id: String, display: String? = nil) async throws {
    let plan = linkedPlan(of: display ?? navigation.targetDisplayID)
    try await changePlaylist(display, editing: plan) { display in
      if let plan {
        try changePlan(plan) { $0.wallpaperIDs.removeAll { $0 == id } }
      } else {
        playlists.remove(id, from: display)
      }
    }
  }

  /// `playlistReorder`: puts the display's list in the order of `ids`. `expected` is the order the
  /// view started from, and the store refuses the change unless that is still the stored order and
  /// `ids` holds exactly the same wallpapers, so a list that changed while the user dragged is never
  /// overwritten. Wallpapers that left the library stay in both arrays.
  func reorderPlaylist(_ ids: [String], expected: [String], display: String? = nil) async throws {
    guard ids.count <= 10_000, expected.count <= 10_000 else { throw InvalidControlValue() }
    let plan = linkedPlan(of: display ?? navigation.targetDisplayID)
    try await changePlaylist(display, editing: plan) { display in
      if let plan {
        try changePlan(plan) { try Self.reorder(&$0, to: ids, expected: expected) }
      } else {
        try playlists.reorder(ids, on: display, expected: expected)
      }
    }
  }

  /// `playlistClearFailures`: wallpapers a rotation skipped for failing are tried again.
  func clearPlaylistFailures(display: String? = nil) async throws {
    try await run(.immediate) { playlists.clearFailures(on: try standaloneDisplayID(display)) }
  }

  /// `playlistSkip` (Change now): the display's rotation moves on to its next wallpaper with a fresh
  /// interval. Refused, with the reason, when the scheduler has nothing to move.
  func skipPlaylist(display: String? = nil) async throws {
    try await run(.immediate) {
      let display = try standaloneDisplayID(display)
      guard playlists.skipHandler?(display) == true else {
        throw WallpaperActionError(
          message: playlists.playlist(for: display).mode == .rotate
            ? L("This display’s playlist has no other wallpaper to change to.")
            : L("This display has no rotating playlist to move along."))
      }
    }
  }

  /// `playlistResume`: a playlist that waits because its display was emptied fills the display.
  func resumePlaylist(display: String? = nil) async throws {
    try await controlPlaylist(.resume, display: display)
  }

  /// The display's playlist waits, with its wallpaper still playing, until it is resumed.
  func pausePlaylist(display: String? = nil) async throws {
    try await controlPlaylist(.pause, display: display)
  }

  /// `playlistPlay`: Installed's Play button and a collection's Play and Shuffle. The display
  /// rotates through `source` (`order`, or the order it already had), changes to its first
  /// wallpaper at once, and keeps its interval or unlock trigger. A display the user emptied is
  /// filled again. Refused, and nothing changes, when `source` holds no wallpaper that can play.
  /// Counts as a manual choice for the automatic selection.
  func playPlaylist(_ source: PlaylistSourceChoice, order: PlaylistOrder? = nil, display: String? = nil)
    async throws
  {
    try await changePlaylist(display, starting: true) { display in
      let current = playlists.playlist(for: display)
      var playlist = try rotation(through: source, from: current)
      playlist.planID = nil
      if let order { playlist.order = order }
      guard hasPlayableWallpaper(playlist) else {
        throw WallpaperActionError(message: L("None of these wallpapers can play on this Mac."))
      }
      // Starting what a stopped display last played starts that playlist, not a copy of it.
      if let saved = current.planID.flatMap(playlists.plan(id:)), saved.playlist == playlist {
        try playlists.applyPlan(saved.id, to: display)
        // A rotation that waits for the unlock or the end of a video has nothing due yet.
        if playlists.nextChange[display] == nil { _ = playlists.skipHandler?(display) }
        return
      }
      playlists.update(display) { $0 = playlist }
      // Already showing the only wallpaper it has is not a failure: the rotation is set either way.
      _ = playlists.skipHandler?(display)
      playlists.setHold(nil, on: display)
    }
  }

  /// Now Playing's Play: a day and night playlist the display last played, which has no source to rotate
  /// through, or else `playPlaylist`.
  func startPlaylist(_ source: PlaylistSourceChoice, order: PlaylistOrder, display: String) async throws {
    if let plan = linkedPlan(of: display), playlists.plan(id: plan)?.playlist.mode == .dayNight {
      try await applyPlaylistPlan(plan, display: display)
    } else {
      try await playPlaylist(source, order: order, display: display)
    }
  }

  /// Whether Installed's `source` (All wallpapers, Favorites or a collection; a display's own list
  /// is not one) holds a wallpaper that can play: what Play and Shuffle are enabled on, by the same
  /// rule `playPlaylist` refuses with, so a source of removed or unsupported wallpapers only offers
  /// disabled buttons.
  func canPlay(_ source: PlaylistSourceChoice) -> Bool {
    _ = revisions.collections
    _ = revisions.metadata
    let base = playlists.playlist(for: targetDisplayID)
    guard let playlist = try? rotation(through: source, from: base) else { return false }
    return hasPlayableWallpaper(playlist)
  }

  /// `historyClear`: forgets what the display showed recently, so Previous has nothing to go back to.
  /// Other displays and the wallpaper files are not touched.
  func clearHistory(display: String? = nil) async throws {
    try await run(.immediate) { store.history.clear(on: try standaloneDisplayID(display)) }
  }

  // MARK: Playlists of the Playlists page

  /// Whether `display` plays the playlist now.
  func isPlaying(_ id: String, on display: String) -> Bool {
    _ = revisions.playlists
    let playlist = playlists.playlist(for: display)
    return playlist.planID == id && playlist.mode != .off
  }

  /// A new playlist of `wallpapers`, named "New playlist" with a number when that is taken.
  func createPlaylist(with wallpapers: [String] = []) async throws -> String {
    var created: PlaylistPlan?
    try await run(.immediateQueued) {
      var playlist = DisplayPlaylist()
      playlist.mode = .rotate
      playlist.source = .list
      playlist.wallpaperIDs = wallpapers.isEmpty ? [] : try installedWallpaperIDs(wallpapers)
      let base = L("New playlist")
      let taken = Set(playlists.plans.map(\.name))
      let name = taken.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }! : base
      created = try playlists.savePlan(name: name, playlist: playlist)
    }
    guard let created else { throw CancellationError() }
    return created.id
  }

  /// One change to a playlist, on every display that plays it.
  func editPlaylist(_ id: String, by edit: PlaylistEdit) async throws {
    try validate(edit)
    try await run(.immediateQueued) { try changePlan(id) { try apply(edit, to: &$0) } }
  }

  /// Answers how many of them the playlist did not hold yet.
  @discardableResult
  func addToPlaylist(_ id: String, wallpapers: [String]) async throws -> Int {
    var added: [String] = []
    try await run(.immediateQueued) {
      let ids = try installedWallpaperIDs(wallpapers)
      try changePlan(id) { playlist in
        added = ids.filter { !playlist.wallpaperIDs.contains($0) }
        playlist.wallpaperIDs += added
      }
    }
    return added.count
  }

  func removeFromPlaylist(_ id: String, wallpapers: [String]) async throws {
    try await run(.immediateQueued) {
      try changePlan(id) { $0.wallpaperIDs.removeAll(where: Set(wallpapers).contains) }
    }
  }

  /// Refused when the playlist changed since `expected` was read.
  func reorderPlaylist(_ id: String, to ids: [String], expected: [String]) async throws {
    try await run(.immediateQueued) {
      try changePlan(id) { try Self.reorder(&$0, to: ids, expected: expected) }
    }
  }

  private static func reorder(_ playlist: inout DisplayPlaylist, to ids: [String], expected: [String]) throws {
    guard playlist.wallpaperIDs == expected, ids.count == expected.count, Set(ids) == Set(expected) else {
      throw PlaylistStore.OrderError.changed
    }
    playlist.wallpaperIDs = ids
  }

  /// The saved playlist `display` plays, or last played when it is stopped.
  private func linkedPlan(of display: String) -> String? {
    playlists.playlist(for: display).planID.flatMap { playlists.plan(id: $0)?.id }
  }

  private func changePlan(_ id: String, _ change: (inout DisplayPlaylist) throws -> Void) throws {
    try playlists.updatePlan(id, change)
    if let plan = playlists.plan(id: id) { try automations.updatePlan(id, to: plan.playlist) }
  }

  // MARK: Saved playlists

  /// `playlistPlanSave`: a named copy of `display`'s playlist. Names follow the collections' rule.
  @discardableResult
  func savePlaylistPlan(name: String, display: String? = nil) async throws -> PlaylistPlan {
    var saved: PlaylistPlan?
    try await run(.immediate) {
      saved = try playlists.savePlan(from: try standaloneDisplayID(display), name: name)
    }
    guard let saved else { throw CancellationError() }
    return saved
  }

  /// `playlistPlanRename`.
  func renamePlaylistPlan(_ id: String, to name: String) async throws {
    try await run(.immediate) { try playlists.renamePlan(id, name: name) }
  }

  /// `playlistPlanDelete`. The displays that play it stop, with their wallpaper still on screen. An
  /// automatic rule that targeted the plan stays and reads as unavailable.
  func deletePlaylistPlan(_ id: String) async throws {
    try await run(.immediate) {
      try playlists.deletePlan(id)
      try automations.forgetPlan(id)
    }
  }

  /// `playlistPlanApply`: the display takes a copy of the plan and the scheduler runs it, waiting
  /// for the display to present again. Takes the display's turn in the activation queue, like a
  /// wallpaper switch, and counts as a manual choice for the automatic selection.
  func applyPlaylistPlan(_ id: String, display: String? = nil) async throws {
    try await controlPlaylist(.apply(plan: id), display: display)
  }

  private func controlPlaylist(_ action: PlaylistPlaybackAction, display: String?) async throws {
    try await action.perform(on: display ?? navigation.targetDisplayID, bridge: store, playlists: playlists,
                             collections: collections, automations: automations)
  }

  // MARK: Helpers

  /// Resolves the display once, then edits its playlist in a queue turn of its own. The display is
  /// checked again when the turn comes: an edit queued behind a switch must not reach a display that
  /// has stopped being independent meanwhile.
  private func changePlaylist(
    _ display: String?, editing plan: String? = nil, starting: Bool = false,
    _ change: @MainActor (String) throws -> Void
  ) async throws {
    let display = try standaloneDisplayID(display)
    let target = store.physicalDisplayID(display)
    try await run(.immediateQueued) {
      _ = try standaloneDisplayID(display)
      try store.validateActivationTarget(display, expectedPhysicalID: target)
      let stillOnDisplay = plan == linkedPlan(of: display)
      if !starting {
        // A deleted plan must never redirect an edit to the new playlist.
        if let plan, playlists.plan(id: plan) == nil { throw LibraryOrganizationError.missingPlan }
        if plan == nil, !stillOnDisplay { throw InvalidControlValue() }
      }
      try change(display)
      if starting || stillOnDisplay { automations.manualChoice?(display) }
    }
  }

  /// The refusals that depend on the edit alone: a value no control offers, before it waits for the
  /// queue.
  private func validate(_ edit: PlaylistEdit) throws {
    switch edit {
    case .interval(let choice) where !choice.isOffered:
      throw InvalidControlValue()
    case .skipRecentDays(let days) where !DisplayPlaylist.skipRecentDayChoices.contains(days):
      throw InvalidControlValue()
    case .smartQuery(let query):
      if let min = query.minimumRating, !WallpaperMetadata.ratingRange.contains(min) {
        throw InvalidControlValue()
      }
      if query.requiredTags.count > SmartPlaylistQuery.maximumTags
        || query.excludedTags.count > SmartPlaylistQuery.maximumTags
      {
        throw InvalidControlValue()
      }
    default:
      break
    }
  }

  /// The edit itself, inside the queue turn: the refusals that depend on the library and on the
  /// collections as they are when the turn comes.
  private func apply(_ edit: PlaylistEdit, to playlist: inout DisplayPlaylist) throws {
    switch edit {
    case .mode(let mode): playlist.mode = mode
    case .source(let source):
      if source == .collection {
        guard let id = playlist.collectionID, collections.collection(id: id) != nil else {
          throw LibraryOrganizationError.missingCollection
        }
      }
      playlist.source = source
    case .collection(let id):
      guard collections.collection(id: id) != nil else { throw LibraryOrganizationError.missingCollection }
      playlist.collectionID = id
      playlist.source = .collection
    case .smartFilter(let filter):
      guard playlist.source == .smart else { throw InvalidControlValue() }
      var query = playlist.effectiveSmartQuery
      filter.apply(to: &query)
      let update = PlaylistEdit.smartQuery(query)
      try validate(update)
      try apply(update, to: &playlist)
    case .smartQuery(let query):
      playlist.smartQuery = SmartPlaylistQuery(
        requiredTags: query.requiredTags,
        excludedTags: query.excludedTags,
        types: query.types,
        minimumRating: query.minimumRating,
        maximumEnergy: query.maximumEnergy,
        favoritesOnly: query.favoritesOnly,
        excludeMature: query.excludeMature)
      playlist.source = .smart
    case .order(let order): playlist.order = order
    case .interval(let choice): choice.apply(to: &playlist)
    case .waitsForClipEnd(let waits): playlist.waitsForClipEnd = waits
    case .skipRecentDays(let days): playlist.skipRecentDays = days
    case .preferHigherRated(let prefer): playlist.preferHigherRated = prefer
    case .dayWallpaper(let id): playlist.dayWallpaperID = try playableWallpaperID(id)
    case .nightWallpaper(let id): playlist.nightWallpaperID = try playableWallpaperID(id)
    // A day that starts when the night does has no length: the planner would call every minute
    // night and put the night wallpaper back each day.
    case .dayStart(let start):
      guard start.minutes != playlist.nightStart else { throw Self.sameStartTimes() }
      playlist.dayStart = start.minutes
    case .nightStart(let start):
      guard start.minutes != playlist.dayStart else { throw Self.sameStartTimes() }
      playlist.nightStart = start.minutes
    }
  }

  private static func sameStartTimes() -> WallpaperActionError {
    WallpaperActionError(message: L("Day and night need different start times."))
  }

  /// `playlist` rotating through `source`. Throws when the source is a collection that is gone.
  private func rotation(through source: PlaylistSourceChoice, from playlist: DisplayPlaylist) throws
    -> DisplayPlaylist
  {
    var playlist = playlist
    playlist.mode = .rotate
    switch source {
    case .all: playlist.source = .all
    case .favorites: playlist.source = .favorites
    case .list: playlist.source = .list
    case .collection(let id):
      guard collections.collection(id: id) != nil else { throw LibraryOrganizationError.missingCollection }
      playlist.source = .collection
      playlist.collectionID = id
    case .smart: playlist.source = .smart
    case .missingCollection: throw LibraryOrganizationError.missingCollection
    }
    return playlist
  }

  /// Whether the rotation has a wallpaper to pick: installed, able to play, and in its source.
  private func hasPlayableWallpaper(_ playlist: DisplayPlaylist) -> Bool {
    if playlist.source == .smart { return smartPlaylistMemberIDs(for: playlist)?.isEmpty == false }
    let members = playlist.collectionID.flatMap { collections.collection(id: $0)?.wallpaperIDs } ?? []
    let held = store.allHeldWallpaperIDs
    let playable = store.librarySnapshot.wallpapers.filter { $0.supported && !held.contains($0.id) }
    return !PlaylistPlanner.members(
      for: playlist,
      library: playable.map(\.id),
      favorites: favoriteIDs,
      collectionIDs: members,
      metadata: metadata.entries
    ).isEmpty
  }

  /// nil, which clears the choice, or an installed wallpaper that can play.
  private func playableWallpaperID(_ id: String?) throws -> String? {
    guard let id else { return nil }
    guard store.librarySnapshot.wallpapers.contains(where: { $0.id == id && $0.supported }) else {
      throw InvalidControlValue()
    }
    return id
  }
}
