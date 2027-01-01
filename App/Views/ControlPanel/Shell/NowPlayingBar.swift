import SwiftUI

/// The bar along the bottom of the window: what the target display is showing, and the previous,
/// play or pause, next, random, playlist and Recently used buttons. While the target display has
/// an active playlist (rotating or Day and night), the line under the title names it and the
/// playlist button is lit.
///
/// The wallpaper's part of the bar is a button: it lights on hover and opens the details, a wider
/// still with the title, its kind, the display and the playback state, and Show in library.
///
/// Play and pause act on every display. Status describes the target even when another display
/// is playing and the global control remains available. Previous, next and random act on
/// the target display only; random is the menu bar's Random Wallpaper, drawn with `dice` because
/// `shuffle` is the playlist's Shuffle order beside it. The equalizer moves only while the
/// wallpaper plays and the window is on screen.
///
/// While a season is on, the bar is the ground its horizon (`SeasonHorizon`) rises from: the
/// horizon's ink in either appearance, its contents in the season's dark palette. What it opens over
/// the window keeps the window's own palette (`panelWindowLook`).
struct NowPlayingBar: View {
  /// The bar's height, which the pages above it give up.
  static let height: CGFloat = 52

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let state = controller.nowPlaying
    let ground = theme.season.map { PanelTheme(season: $0, appearance: .dark) }
    let barBackground =
      theme.season.map {
        SeasonHorizon.ink(for: $0).color.opacity(
          theme.seasonalGroundOpacity(reduceTransparency: reduceTransparency))
      } ?? theme.surfaceFill(reduceTransparency: reduceTransparency)
    bar(state)
      .background(barBackground)
      .overlay(alignment: .top) {
        if ground == nil {
          Rectangle().fill(theme.surface.line.color).frame(height: 0.5)
        }
      }
      .environment(\.panelTheme, ground ?? theme)
      .environment(\.panelWindowTheme, theme)
      .tint((ground ?? theme).accent.accent.color)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: state.accessibilityLabel))
      .accessibilityValue(Text(verbatim: state.status))
      .accessibilityIdentifier("now-playing")
  }

  private func bar(_ state: NowPlayingState) -> some View {
    let shell = controller.shell
    return HStack(spacing: 12) {
      NowPlayingSummary(state: state)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 20)
      HStack(spacing: 2) {
        NowPlayingControl(
          systemImage: "backward.fill", label: L("Previous wallpaper"),
          isEnabled: state.canGoPrevious && !shell.isPreviousBusy,
          identifier: "now-playing-previous"
        ) { shell.previousWallpaper() }
        NowPlayingControl(
          systemImage: state.showsPlay ? "play.fill" : "pause.fill", label: state.playbackLabel,
          isEnabled: state.canTogglePlayback && !shell.isPlaybackBusy, isProminent: true,
          identifier: "now-playing-toggle"
        ) { shell.togglePlayback() }
        NowPlayingControl(
          systemImage: "forward.fill", label: L("Next wallpaper"),
          isEnabled: state.canGoNext && !shell.isNextBusy, identifier: "now-playing-next"
        ) { shell.nextWallpaper() }
        NowPlayingControl(
          systemImage: "dice", label: L("Random wallpaper"),
          isEnabled: state.canPickRandom && !shell.isRandomBusy, identifier: "now-playing-random"
        ) { shell.randomWallpaper() }
        NowPlayingPlaylistButton()
        history(shell)
      }
      .frame(width: 240)
    }
    .padding(.horizontal, 10)
    .frame(height: Self.height)
    .frame(maxWidth: .infinity)
  }

  /// Recently used: opens the target display's history in a popover above the bar.
  private func history(_ shell: ShellModel) -> some View {
    NowPlayingControl(
      systemImage: "clock.arrow.circlepath", label: L("Recently used"),
      identifier: "now-playing-history"
    ) {
      let isOpen = shell.activePopover == .history
      shell.popover(.history).wrappedValue = !isOpen
    }
    // Upward: the bar is at the bottom of the window, so one below would be pushed back up by the
    // screen edge.
    .popover(isPresented: shell.popover(.history), arrowEdge: .top) {
      RecentlyUsedPopover().panelPresentationLocale().panelWindowLook()
    }
  }
}

/// The wallpaper's part of the bar: its still, its title, and under it the display and the
/// equalizer, or what to do when nothing plays. A click opens the details above it.
private struct NowPlayingSummary: View {
  let state: NowPlayingState

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let shell = controller.shell
    Button {
      let isOpen = shell.activePopover == .nowPlaying
      shell.popover(.nowPlaying).wrappedValue = !isOpen
    } label: {
      HStack(spacing: 10) {
        NowPlayingCover(source: state.item?.still, width: 58, height: 36, cornerRadius: 7)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: state.title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.surface.text.color)
            .lineLimit(1)
            .truncationMode(.tail)
          HStack(spacing: 5) {
            if state.isEqualizerRunning {
              Equalizer(isPlaying: true, barWidth: 2, height: 9)
                .foregroundStyle(theme.accent.accent.color)
            } else if let playback = state.playback {
              Image(systemName: playback.symbol)
                .font(.panel(.caption))
                .foregroundStyle(theme.surface.muted.color)
                .accessibilityHidden(true)
            }
            Text(verbatim: state.item == nil ? state.detail : displayName(state))
              .font(.system(size: 11))
              .foregroundStyle(theme.surface.muted.color)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        Image(systemName: "chevron.up")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(theme.surface.faint.color)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(NowPlayingSummaryStyle())
    .help(state.help)
    .accessibilityLabel(Text(verbatim: state.title))
    .accessibilityValue(Text(verbatim: state.item == nil ? state.detail : state.status))
    .accessibilityHint(Text("Details"))
    .accessibilityIdentifier("now-playing-details")
    .popover(isPresented: shell.popover(.nowPlaying), arrowEdge: .top) {
      NowPlayingDetails().panelPresentationLocale().panelWindowLook()
    }
  }

  /// The target display as the toolbar's menu button names it, which is what the line has room
  /// for, and what it rotates through (or Day and night); the details and VoiceOver keep the full
  /// title.
  private func displayName(_ state: NowPlayingState) -> String {
    let name = NowPlayingBar.displayName(state, controller: controller)
    if let playback = state.playback, !playback.isPlaying, playback.phase != .displayed {
      return "\(playback.status) · \(name)"
    }
    return name
  }
}

extension NowPlayingBar {
  /// The short subtitle under the Now Playing title: the target display's short name, followed by
  /// an active temporary override, active playlist, or automatic wallpaper rule.
  @MainActor static func displayName(_ state: NowPlayingState, controller: PanelController) -> String {
    let displays = controller.targetDisplays
    let target = displays.first { $0.id == controller.targetDisplayID }
    let name = target?.shortLabel(among: displays) ?? state.displayTitle
    let automation = NowPlayingAutomation(controller: controller)
    if let automation, automation.isOverride {
      return "\(name) · \(automation.shortTitle)"
    }
    if let rotation = NowPlayingRotation(controller: controller) {
      return "\(name) · \(rotation.title)"
    }
    if let automation {
      return "\(name) · \(automation.shortTitle)"
    }
    return name
  }
}

extension EnvironmentValues {
  /// The window's palettes inside a part that wears others (the Now Playing bar in a season), for
  /// what that part opens over the window. Nil elsewhere.
  @Entry var panelWindowTheme: PanelTheme?
}

extension View {
  /// Gives a popover opened from a part with palettes of its own the window's palettes back.
  func panelWindowLook() -> some View {
    modifier(PanelWindowLook())
  }
}

private struct PanelWindowLook: ViewModifier {
  @Environment(\.panelWindowTheme) private var window

  func body(content: Content) -> some View {
    if let window {
      content.environment(\.panelTheme, window).tint(window.accent.accent.color)
    } else {
      content
    }
  }
}

/// The summary's look: a rounded area that fills on hover and press, so it reads as something to
/// click.
private struct NowPlayingSummaryStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    NowPlayingSummaryBody(configuration: configuration)
  }
}

private struct NowPlayingSummaryBody: View {
  let configuration: ButtonStyleConfiguration

  @Environment(\.panelTheme) private var theme
  @State private var isHovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    configuration.label
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .background(fill, in: shape)
      .contentShape(shape)
      .onHover { isHovering = $0 }
  }

  private var fill: Color {
    if configuration.isPressed { return theme.surface.pressed.color }
    return isHovering ? theme.surface.hover.color : .clear
  }
}

/// The details the bar opens: the wallpaper's still at a size that shows it, its title and kind, the
/// display and the playback state, and Show in library. With nothing on the target display it says
/// what to do instead.
struct NowPlayingDetails: View {
  static let width: CGFloat = 320

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let state = controller.nowPlaying
    let display = controller.targetDisplayID
    let change = controller.wallpaperChangeStatus(for: display)
    ViewThatFits(in: .vertical) {
      content(state, display: display, change: change).fixedSize(horizontal: false, vertical: true)
      ScrollView { content(state, display: display, change: change) }
    }
    .frame(maxHeight: 430)
    .frame(width: Self.width)
    .accessibilityIdentifier("now-playing-popover")
  }

  private func content(_ state: NowPlayingState, display: String, change: WallpaperChangeStatus) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        if let item = state.item {
          NowPlayingCover(source: item.still, width: 76, height: 56, cornerRadius: 9)
        }
        VStack(alignment: .leading, spacing: 3) {
          Text("Now Playing").panelFont(.eyebrow).foregroundStyle(theme.surface.muted.color)
          Text(verbatim: state.title)
            .font(.panel(.headline)).lineLimit(3).textSelection(.enabled)
          if let item = state.item {
            Text(verbatim: item.kind.label).foregroundStyle(theme.surface.muted.color)
          } else if let id = state.playback?.wallpaperID {
            Text(verbatim: id).lineLimit(2).textSelection(.enabled)
          }
        }
      }
      Divider()
      if !state.displayTitle.isEmpty { fact("display", state.displayTitle) }
      if let playback = state.playback {
        fact(playback.symbol, playback.status)
        if let detail = playback.detail {
          Text(verbatim: detail).foregroundStyle(theme.surface.muted.color).textSelection(.enabled)
        }
        if let title = playback.recoveryTitle {
          Button {
            controller.shell.closePopover()
            controller.launch(PanelActionCoordinator.key("playbackRecovery", id: display)) {
              try await controller.recoverPlayback(playback)
            }
          } label: { Text(verbatim: title) }
          .buttonStyle(.panelCardLink)
          .disabled(controller.isStoreBusy)
          .accessibilityIdentifier("now-playing-recovery")
        }
      }
      if let source = change.sourceLabel {
        fact("arrow.triangle.branch", source)
      }
      if let hold = change.holdLabel { fact("pause.circle", hold) }
      if let next = change.nextLabel { fact("clock", next) }
      if let masked = change.maskedScheduleLabel { fact("calendar.badge.clock", masked) }
      if let failure = change.failure {
        Text(verbatim: failure).foregroundStyle(theme.surface.danger.color).textSelection(.enabled)
        if let key = change.retryKey {
          Button("Retry") {
            controller.shell.closePopover()
            controller.launch(PanelActionCoordinator.key("retryAutomation", id: display)) {
              try await controller.retryAutomation(display: display, expectedKey: key)
            }
          }
          .buttonStyle(.panelCardLink)
          .disabled(controller.isStoreBusy)
          .accessibilityIdentifier("now-playing-retry-automation")
        }
      }
      if state.hasWallpaper {
        Text("Play and pause affect all displays.")
          .font(.panel(.footnote))
          .foregroundStyle(theme.surface.muted.color)
      }
      TagFlow(spacing: 10) {
        if let item = state.item {
          Button("Show in library") {
            controller.shell.closePopover()
            controller.shell.showInstalled(item.id)
          }
          .buttonStyle(.panelSecondary)
          .disabled(controller.isBusy(PanelActionCoordinator.key("showInstalled", id: item.id)))
          .help(state.showInLibraryLabel ?? "")
          .accessibilityLabel(Text(verbatim: state.showInLibraryLabel ?? L("Show in library")))
          .accessibilityIdentifier("now-playing-show-in-library")
        }
        if state.playback?.recovery != .displays {
          Button(SettingsSection.displays.openTitle) {
            controller.shell.closePopover()
            controller.launch("openSettings") { try await controller.openSettings(.displays) }
          }
          .buttonStyle(.panelCardLink)
        }
      }
    }
    .font(.panel(.callout))
    .foregroundStyle(theme.surface.text.color)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
  }

  private func fact(_ symbol: String, _ value: String) -> some View {
    Label {
      Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: symbol).foregroundStyle(theme.surface.muted.color)
    }
  }
}
