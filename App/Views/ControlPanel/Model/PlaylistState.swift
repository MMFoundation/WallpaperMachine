import Foundation

/// What Settings › Displays shows of one display's playlist: the saved settings and the run state
/// the scheduler keeps beside them.
struct PlaylistState: Equatable, Sendable {
  let display: String
  let playlist: DisplayPlaylist
  /// When the display changes on its own next; nil until the scheduler dates it.
  let nextChange: Date?
  /// While a change that fell due waits for the video on screen to finish: when it is made anyway.
  var clipWaitLimit: Date? = nil
  /// Why the playlist waits, either for an explicit resume or for a cleared display to be filled.
  let hold: PlaylistStore.Hold?
  var isHeld: Bool { hold != nil }
  /// Wallpapers a rotation skips for a while because they failed to load, by id.
  let skipped: [SkippedWallpaper]
  /// How many wallpapers of the display's own list are still in the library, the count the
  /// Wallpapers menu shows. The stored list also keeps ids that left it.
  let listedCount: Int
  /// The Wallpapers menu's selection.
  let source: PlaylistSourceChoice
  /// Membership before temporary cooldowns. Nil until the relevant local manifests are ready.
  var smartCandidateCount: Int?

  @MainActor static func membershipNote(_ count: Int?) -> String {
    switch count {
    case nil: L("Checking local wallpaper tags…")
    case 0: L("No installed wallpapers match these rules.")
    case 1: L("Matches 1 wallpaper.")
    case let count?: L("Matches \(count) wallpapers.")
    }
  }

  struct SkippedWallpaper: Identifiable, Equatable, Sendable {
    let id: String
    let message: String
    let retryAfter: Date
  }

  /// The Change wallpaper menu's selection.
  var interval: IntervalChoice { .current(for: playlist) }

  /// A held playlist is shown as paused only while it has something to resume; a playlist that is
  /// off waits for nothing.
  var showsResume: Bool { isHeld && playlist.mode != .off }

  /// What the Wallpapers menu says for the source in use: also the name Now Playing gives the
  /// rotation.
  @MainActor func sourceTitle(collections: [CollectionRow]) -> String {
    switch source {
    case .all: L("All wallpapers")
    case .favorites: L("Favorites")
    case .list: L("This display’s list (\(listedCount))")
    case .collection(let id): collections.first { $0.id == id }?.name ?? L("A collection that no longer exists")
    case .smart: L("Smart playlist")
    case .missingCollection: L("A collection that no longer exists")
    }
  }

  /// When the rotation changes next, in words.
  @MainActor var nextNote: String {
    if showsResume { return L("Playlist paused") }
    if playlist.trigger == .unlock {
      return L("Changes when you unlock the Mac, while wallpapers are playing.")
    }
    if playlist.trigger == .clipEnd, nextChange == nil || nextChange == .distantPast {
      return L("Changes when the video finishes, while wallpapers are playing.")
    }
    // The deadline has passed while the video plays: the change comes when the clip ends.
    if let limit = clipWaitLimit {
      let time = Self.changeTime(limit, locale: PanelLocale.shared.locale)
      return L("When the video finishes, by \(time) at the latest.")
    }
    if let time = nextChangeText(locale: PanelLocale.shared.locale) {
      return L("Around \(time), if wallpapers are playing then.")
    }
    return L("Starts counting once wallpapers play.")
  }

  /// `nextChange` as the page worded it: the time alone when it falls today, with the short weekday
  /// otherwise, in `locale`'s language and conventions. Nil when the change is not dated, or only
  /// marked as due at once (`.distantPast`, a playlist just applied) and waiting for playback.
  func nextChangeText(now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String? {
    guard let nextChange, nextChange != .distantPast else { return nil }
    return Self.changeTime(nextChange, now: now, locale: locale, calendar: calendar)
  }

  static func changeTime(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
    var calendar = calendar
    calendar.locale = locale
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    return calendar.isDate(date, inSameDayAs: now)
      ? date.formatted(style.hour().minute())
      : date.formatted(style.weekday(.abbreviated).hour().minute())
  }
}

/// Read-only explanation for a single display. It never asks the scheduler to evaluate,
/// picks a random wallpaper, touches disk or starts a timer. The selection source is
/// independent of whether the renderer can play and whether this playlist is paused.
struct WallpaperChangeStatus: Equatable, Sendable {
  var sourceLabel: String?
  var nextLabel: String?
  var maskedScheduleLabel: String?
  var failure: String?
  var retryKey: String?
  var hold: PlaylistStore.Hold?

  @MainActor var holdLabel: String? {
    switch hold {
    case .userPaused: L("Playlist paused")
    case .removedWallpaper:
      L("This display’s wallpaper was removed, so its playlist waits until you choose a wallpaper or resume it.")
    case nil: nil
    }
  }

  @MainActor static func current(
    display: String, store: BridgeStore, playlists: PlaylistStore? = nil,
    automations: WallpaperAutomationStore? = nil, collections: WallpaperCollectionStore? = nil,
    now: Date = Date(), calendar: Calendar = .autoupdatingCurrent
  ) -> Self {
    guard store.settingsSnapshot.displays.contains(where: {
      $0.displayId == display && $0.isIndependent && store.isAttachedPlaybackTarget(display, title: $0.title)
    })
    else { return .init() }
    let playlists = playlists ?? .shared
    let rules = automations ?? .shared
    let playlist = playlists.playlist(for: display)
    let status = rules.selectionStatus[display] ?? .init()
    let configuration = rules.configuration(for: display)
    let override = rules.activeOverrides[display]
    let manuallyChosen = rules.manualSelections.contains(display) || rules.focusRestore[display]?.preserveWallpaper == true
    let isMasked = override != nil || status.desktopPinned
    // Screen Time alone counts as covered. The scheduler can still rotate once
    // while out of sight. Other global suspensions stop rotation altogether.
    let policy = store.displayPresentation
    let globallySuspended = policy.global != .running && !policy.screenTime
    let paused = status.playbackPaused || store.appSnapshot.playbackState == .paused
      || (globallySuspended && !(override == .focus && status.pending == .change))
    let held = playlist.mode == .off ? nil : playlists.holds[display]
    var answer = Self(failure: rules.errors[display], retryKey: rules.retryKey(for: display), hold: held)

    func time(_ date: Date) -> String {
      PlaylistState.changeTime(date, now: now, locale: PanelLocale.shared.locale, calendar: calendar)
    }
    func title(_ target: WallpaperAutomationTarget) -> String {
      switch target.kind {
      case .wallpaper:
        if store.allHeldWallpaperIDs.contains(target.id) { return L("Unavailable") }
        return store.librarySnapshot.wallpapers.first { $0.id == target.id && $0.supported }?.title ?? L("Unavailable")
      case .playlist:
        return playlists.plan(id: target.id)?.name ?? L("Unavailable")
      }
    }
    let rule: String? = switch override {
    case .focus: L("Focus")
    case .app: L("App rules")
    case .battery: L("Battery")
    case nil where status.desktopPinned: L("Wallpaper per Desktop")
    case nil where status.waitingForDesktop: nil
    case nil where configuration.ruleMode == .schedule && configuration.rules.contains(where: \.isEnabled):
      L("Time schedule")
    case nil where configuration.ruleMode == .appearance && (configuration.light != nil || configuration.dark != nil):
      L("Follow system appearance")
    case nil: nil
    }
    let plan: String?
    if playlist.mode == .off {
      plan = nil
    } else if let id = playlist.planID, let saved = playlists.plan(id: id) {
      plan = saved.name
    } else if playlist.mode == .dayNight {
      plan = L("Day and night")
    } else {
      plan = switch playlist.source {
      case .all: L("All wallpapers")
      case .favorites: L("Favorites")
      case .list: L("Wallpaper rotation")
      case .smart: L("Smart playlist")
      case .collection: playlist.collectionID.flatMap { (collections ?? .shared).collection(id: $0)?.name }
        ?? L("A collection that no longer exists")
      }
    }
    let sources = [manuallyChosen ? L("Manual choice") : rule, plan].compactMap { $0 }
    answer.sourceLabel = sources.isEmpty ? nil : sources.joined(separator: " · ")

    let scheduled = rules.next[display]
    let scheduledLabel = scheduled.map { L("Scheduled for \(time($0.date)) · \(title($0.target))") }
    if isMasked, let scheduledLabel {
      answer.maskedScheduleLabel = L("\(scheduledLabel) · overridden on this desktop")
    }
    // A waiting or failed operation is distinct from a future schedule. An override may
    // resolve to another override before the schedule can apply again.
    if status.pending != nil {
      answer.nextLabel = paused ? L("Waiting for playback to resume.")
        : status.pending == .restoration ? L("Restoring the previous selection…") : L("Automatic change pending.")
      return answer
    }
    let nextRule = isMasked || status.waitingForDesktop ? nil : scheduled
    let rotating = playlist.mode != .off && held == nil
    if paused, rotating || nextRule != nil {
      answer.nextLabel = L("Waiting for playback to resume.")
      return answer
    }
    let due = playlists.nextChange[display]
    let clipLimit = playlists.clipWaits[display]
    let available = playlists.availability[display]
    if let timer = playlists.sleepTimerEnd, timer > now,
      let deadline = rotating ? due : nextRule?.date, deadline > timer, clipLimit == nil,
      nextRule.map({ $0.date > timer }) ?? true {
      answer.nextLabel = L("Sleep timer pauses playback at \(time(timer)).")
      return answer
    }
    if let nextRule, !rotating || (clipLimit == nil && due.map { nextRule.date <= $0 } == true) {
      answer.nextLabel = scheduledLabel
      return answer
    }
    if rotating {
      if available == .changedOutOfSight {
        answer.nextLabel = L("Rotation resumes when this display is visible.")
      } else if let clipLimit {
        answer.nextLabel = L("When the video finishes, by \(time(clipLimit)) at the latest.")
      } else if playlist.mode == .rotate && playlist.trigger == .unlock {
        answer.nextLabel = L("Changes when you unlock the Mac, while wallpapers are playing.")
      } else if let due, due <= now {
        answer.nextLabel = available == .waitingForPlayback
          ? L("Waiting for playback to resume.") : L("Automatic change pending.")
      } else if let due, playlist.mode == .dayNight {
        let phase = PlaylistPlanner.phase(
          at: due, dayStart: playlist.dayStart, nightStart: playlist.nightStart, calendar: calendar).phase
        let target = phase == .day ? playlist.dayWallpaperID : playlist.nightWallpaperID
        let name = target.map { title(.init(kind: .wallpaper, id: $0)) } ?? L("Leave as it is")
        answer.nextLabel = L("Scheduled for \(time(due)) · \(name)")
      } else if let due {
        answer.nextLabel = L("Around \(time(due)), if wallpapers are playing then.")
      } else if playlist.advancesAtClipEnd {
        answer.nextLabel = L("Changes when the video finishes, while wallpapers are playing.")
      } else {
        answer.nextLabel = L("Starts counting once wallpapers play.")
      }
      // Unlock and clip end have no predictable time relative to the next rule.
      if nextRule != nil, let scheduledLabel, due == nil || clipLimit != nil, let note = answer.nextLabel {
        answer.nextLabel = "\(note) \(scheduledLabel)"
      }
    } else if let override {
      answer.nextLabel = switch override {
      case .focus: L("Rechecks the wallpaper when Focus ends.")
      case .battery: L("Rechecks the wallpaper when power returns.")
      case .app: L("Rechecks the wallpaper when the app rule ends.")
      }
    } else if status.waitingForDesktop {
      answer.nextLabel = L("Waiting for desktop information.")
    } else if status.desktopPinned {
      answer.nextLabel = L("Different wallpaper for each desktop")
    } else if configuration.ruleMode == .appearance, rule != nil {
      answer.nextLabel = L("When the system appearance changes.")
    }
    return answer
  }
}

extension PanelController {
  func wallpaperChangeStatus(for display: String) -> WallpaperChangeStatus {
    _ = revisions.playlists
    _ = revisions.collections
    _ = revisions.automationSettings
    _ = revisions.automationStatus
    return .current(
      display: display, store: store, playlists: playlists, automations: automations, collections: collections)
  }
}
