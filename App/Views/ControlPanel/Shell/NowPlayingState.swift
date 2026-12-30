import Foundation

/// The window's Now Playing bar: what the target display shows and which controls work.
///
/// Transport acts globally, navigation locally. The selected display can be suspended,
/// loading or missing its source while another display continues to play.
struct NowPlayingState: Equatable {
  var playback: DisplayPlayback?
  /// The target display's name; empty when the target is not in the display list.
  var displayTitle: String
  /// The wallpaper the target display shows, when it is in the library. A wallpaper that is not
  /// installed leaves the card empty even though the display has an assignment.
  var item: LibraryRow?
  /// Whether any display shows a wallpaper.
  var hasWallpaper: Bool
  var isPaused: Bool
  /// The card's title: the wallpaper's, or that the display shows nothing.
  var title: String
  /// "No wallpaper playing", "Playback paused" or "Playback running".
  var status: String
  /// The line under the title: the status, or how to apply a wallpaper when nothing plays anywhere.
  var detail: String
  /// The title bar tooltip of the card.
  var help: String
  /// "Now playing on {display}".
  var accessibilityLabel: String
  /// "Show {title} in your library" for the artwork button; nil with no wallpaper.
  var showInLibraryLabel: String?
  /// The toggle's label: what pressing it does.
  var playbackLabel: String
  /// The toggle shows Play when nothing plays or playback is paused, Pause otherwise.
  var showsPlay: Bool
  /// The equalizer runs only while the shown wallpaper plays.
  var isEqualizerRunning: Bool
  /// The toggle is locked while a command runs, and without any wallpaper to play or pause.
  var canTogglePlayback: Bool
  /// Previous needs a previous wallpaper on a display that can show its own.
  var canGoPrevious: Bool
  /// Next needs such a display and a supported wallpaper other than the one it shows.
  var canGoNext: Bool
  /// Random needs such a display and another wallpaper of the library that can play and is not
  /// held back after a crash, the menu bar's Random Wallpaper rule.
  var canPickRandom: Bool

  /// - Parameters:
  ///   - target: The display being targeted; nil if it is no longer in the display list.
  ///   - item: The library row of the target's wallpaper.
  ///   - hasWallpaper: Whether any display shows a wallpaper.
  ///   - hasOtherWallpaper: Whether the library holds a supported wallpaper other than the
  ///     target's own.
  ///   - hasRandomCandidate: Whether the library holds a supported wallpaper other than the
  ///     target's own that is not held back after a crash, which Random may pick.
  ///   - previousID: The wallpaper Previous would apply.
  ///   - isBusy: A command runs, or a wallpaper is being applied.
  @MainActor
  static func make(
    target: TargetDisplayOption?, item: LibraryRow?, hasWallpaper: Bool, hasOtherWallpaper: Bool,
    hasRandomCandidate: Bool, previousID: String?, isPaused: Bool, isBusy: Bool,
    playback: DisplayPlayback? = nil
  ) -> NowPlayingState {
    let isUsable = playback?.isSelectable ?? target?.isSelectable ?? false
    let globalStatus = !hasWallpaper ? L("No wallpaper playing") :
      isPaused ? L("Playback paused") : L("Playback running")
    let empty = playback?.phase == .empty
    let status = empty && (!hasWallpaper || isPaused) ? globalStatus : playback?.status ?? globalStatus
    let showHint = !hasWallpaper && (empty || playback == nil)
    let absent = item == nil && playback?.isMissing == true
    let subtitle = absent ? playback?.wallpaperID ?? status : status
    let display = target?.title ?? ""
    return NowPlayingState(
      playback: playback,
      displayTitle: display, item: item, hasWallpaper: hasWallpaper, isPaused: isPaused,
      title: item?.title ?? (absent ? L("Wallpaper unavailable") : L("Nothing on this display")),
      status: status,
      detail: showHint ? L("Double-click a wallpaper or choose Apply wallpaper.") : subtitle,
      help: item == nil ? status : "\(display) · \(status)",
      accessibilityLabel: L("Now playing on \(display)"),
      showInLibraryLabel: item.map { L("Show \($0.title) in your library") },
      playbackLabel: !hasWallpaper
        ? L("No wallpaper playing")
        : isPaused ? L("Resume all wallpapers") : L("Pause all wallpapers"),
      showsPlay: !hasWallpaper || isPaused,
      isEqualizerRunning: item != nil && !isPaused && (playback?.isPlaying ?? true),
      canTogglePlayback: !isBusy && hasWallpaper,
      canGoPrevious: previousID != nil && isUsable, canGoNext: isUsable && hasOtherWallpaper,
      canPickRandom: isUsable && hasRandomCandidate)
  }
}
