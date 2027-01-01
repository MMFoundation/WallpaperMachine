import SwiftUI

/// One Quick Settings tile as the page shows it: which setting it switches, whether it is on, and
/// what its state line says in place of On or Off.
///
/// Every tile switches the same preference as the full row of that setting, through the same key, so
/// pressing one moves the other. The rules of which tiles exist and when one cannot be pressed are
/// here, as plain values, and the view only draws them.
struct QuickTile: Identifiable, Equatable {
  let key: SettingsSwitchKey
  /// The glyph in the tile's disc.
  let symbol: String
  let isOn: Bool
  /// False when the setting cannot be changed now, for a reason of its own (a login item outside
  /// Applications, a desktop picture the lock screen owns, a lock screen the Mac cannot offer).
  /// The Mac being busy is not part of it.
  let isEnabled: Bool
  /// Shown beneath the title instead of On or Off: "Unavailable", "Needs approval", the service's
  /// status while it works. Nil while there is nothing to say.
  let note: String?
  /// "Experimental" follows the state line, for the two features that are.
  let isExperimental: Bool

  var id: SettingsSwitchKey { key }

  /// The tiles of the page, in order. Active Display Only is offered only with two displays, or
  /// while it is on so it can be turned off. `isOn` is what each tile shows, drafts included.
  @MainActor
  static func tiles(for controller: PanelController, isOn: (SettingsSwitchKey) -> Bool)
    -> [QuickTile]
  {
    let login = controller.generalSettings.launchAtLogin
    let lock = controller.lockScreenState
    let saver = controller.screenSaverState
    let muted = isOn(.wallpapersMuted)
    var tiles = [
      QuickTile(
        key: .launchAtLogin, symbol: "power", isOn: isOn(.launchAtLogin),
        isEnabled: controller.isSwitchEnabled(.launchAtLogin), note: login.tileNote,
        isExperimental: false),
      QuickTile(
        key: .wallpapersMuted, symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
        isOn: muted, isEnabled: true, note: muteAllNote(for: controller, isOn: muted),
        isExperimental: false),
      QuickTile(
        key: .lockScreenEnabled, symbol: "lock.fill", isOn: isOn(.lockScreenEnabled),
        isEnabled: controller.isSwitchEnabled(.lockScreenEnabled), note: lock.tileNote,
        isExperimental: true),
      QuickTile(
        key: .screenSaverEnabled, symbol: "play.display", isOn: isOn(.screenSaverEnabled),
        isEnabled: controller.isSwitchEnabled(.screenSaverEnabled), note: saver.tileNote,
        isExperimental: true),
      QuickTile(
        key: .writeDesktopPicture, symbol: "desktopcomputer", isOn: isOn(.writeDesktopPicture),
        isEnabled: controller.isSwitchEnabled(.writeDesktopPicture), note: nil, isExperimental: false),
      desktopWallpapersTile(for: controller, isOn: isOn(.desktopWallpapers)),
    ]
    if controller.playbackSettings.showsActiveDisplayOnly {
      tiles.append(
        QuickTile(
          key: .playOnlyOnActiveDisplay, symbol: "cursorarrow",
          isOn: isOn(.playOnlyOnActiveDisplay), isEnabled: true, note: nil, isExperimental: false))
    }
    tiles += [
      QuickTile(
        key: .hideAfterActivating, symbol: "macwindow", isOn: isOn(.hideAfterActivating),
        isEnabled: true, note: nil, isExperimental: false),
      QuickTile(
        key: .livePropertyEdits, symbol: "eye.fill", isOn: isOn(.livePropertyEdits),
        isEnabled: true, note: nil, isExperimental: false),
    ]
    return tiles
  }

  /// Wallpaper per Desktop, for the display the Library applies wallpapers to. With several displays
  /// its state line names that display; one that cannot have it explains why.
  @MainActor
  private static func desktopWallpapersTile(for controller: PanelController, isOn: Bool) -> QuickTile {
    let enabled = controller.isSwitchEnabled(.desktopWallpapers)
    let displays = controller.targetDisplays
    var note: String?
    if !enabled {
      note = desktopUnavailableReason(controller)
    } else if displays.filter(\.isSelectable).count > 1, let target = controller.targetDisplay {
      note = "\(isOn ? L("On") : L("Off")) · \(target.shortLabel(among: displays))"
    }
    return QuickTile(
      key: .desktopWallpapers, symbol: "rectangle.3.group", isOn: isOn, isEnabled: enabled, note: note,
      isExperimental: false)
  }

  @MainActor
  private static func desktopUnavailableReason(_ controller: PanelController) -> String {
    guard let target = controller.targetDisplay, target.isSelectable,
      let reason = controller.automationState(for: target.id).spacesUnavailableReason
    else { return L("Choose a connected, enabled independent display. A mirror follows its source wallpaper.") }
    return DisplaysDesktopRows.unavailableText(reason)
  }

  /// Mute All, while off, names the wallpapers muted on their own in the inspector, so a wallpaper
  /// that stays silent with Mute All off is not a surprise. On, every wallpaper is silent anyway.
  @MainActor
  private static func muteAllNote(for controller: PanelController, isOn: Bool) -> String? {
    let count = controller.playbackSettings.mutedWallpaperCount
    guard !isOn, count > 0 else { return nil }
    return "\(L("Off")) · \(L("\(count) muted separately"))"
  }

  /// The state itself: the note when there is one, else On or Off.
  @MainActor var state: String { note ?? (isOn ? L("On") : L("Off")) }

  /// The state line: the state, then "· Experimental" where it applies.
  @MainActor var stateLine: String {
    isExperimental ? "\(state) · \(L("Experimental"))" : state
  }
}

/// Native switches keep keyboard, accessibility and pending-value behavior
/// consistent with the same preferences on their full Settings pages.
struct QuickTileView: View {
  let tile: QuickTile
  let title: String
  let isLocked: Bool
  let action: () -> Void

  @Environment(\.panelTheme) private var theme

  var body: some View {
    Toggle(
      isOn: Binding(get: { tile.isOn }, set: { value in
        if value != tile.isOn { action() }
      })
    ) {
      HStack(spacing: 11) {
        Image(systemName: tile.symbol)
          .font(.panel(.control))
          .foregroundStyle(tile.isOn ? theme.accent.accent.color : theme.surface.muted.color)
          .frame(width: 20)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: title)
            .font(.panel(.body))
            .foregroundStyle(theme.surface.text.color)
            .fixedSize(horizontal: false, vertical: true)
          if tile.note != nil || tile.isExperimental {
            Text(verbatim: tile.stateLine)
              .font(.panel(.footnote))
              .foregroundStyle(theme.surface.muted.color)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .toggleStyle(.switch)
    .controlSize(.small)
    .disabled(!tile.isEnabled || isLocked)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityValue(Text(verbatim: tile.stateLine))
    .accessibilityIdentifier("quick.tile.\(tile.key.rawValue)")
  }
}
