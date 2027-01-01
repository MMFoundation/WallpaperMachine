import AppKit
import SwiftUI

/// One wallpaper of the Installed grid: its cover, its title and type, the marks it wears, the
/// controls that appear over it, and what a click on it does.
///
/// The tile draws state it reads itself (the ticked and chosen state, the Active pill, the apply
/// ring), so a tick or a download tick re-renders the tiles on screen and never rebuilds the rows
/// they come from.
struct InstalledTile: View {
  let row: LibraryRow
  /// The wallpapers other displays show, which the page works out once for every tile.
  let otherDisplayIDs: Set<String>

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.libraryCollectionTile) private var collectionTile
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

  /// Whether the check and the heart stay in the tile while they are hidden, so VoiceOver and
  /// Switch Control can always reach them. Otherwise they are built only while they show: two
  /// hidden buttons in every tile were most of what a new row cost to build, and scrolling builds
  /// a row at every step, so they made the grid drop frames.
  private var keepsHiddenControls: Bool { voiceOverEnabled || switchControlEnabled }

  var body: some View {
    let model = controller.library
    let isChecked = model.isChecked(row.id)
    let isChosen = controller.selectedWallpaperID == row.id
    let isFavorite = controller.favoriteIDs.contains(row.id)
    let isArming = model.armingID == row.id
    let marks = LibraryTileMarks(row, isFavorite: isFavorite)
    let chrome = LibraryTileChrome(
      isChecked: isChecked, isChosen: isChosen, isFavorite: isFavorite,
      isHovering: collectionTile?.isHovering ?? false,
      isFocused: collectionTile?.isFocused ?? false, isArming: isArming, isSelecting: model.isSelecting,
      hasSelection: !model.selection.isEmpty)
    let kind = row.kind.label
    let isStrip = model.viewMode == .preview
    let rating = controller.wallpaperMetadata(for: row.id).rating
    let detail = detailLine(kind: kind, rating: rating)
    Group {
      if model.viewMode == .displays {
        compactRow(model, chrome: chrome, checked: isChecked, chosen: isChosen,
                   favorite: isFavorite, arming: isArming, marks: marks, detail: detail)
      } else {
        artTile(model, chrome: chrome, checked: isChecked, chosen: isChosen, favorite: isFavorite,
                arming: isArming, marks: marks, subtitle: isStrip ? nil : detail)
      }
    }
    .scaleEffect(isArming ? 0.97 : 1)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: isArming)
    .onTapGesture { click(model) }
    .contextMenu {
      WallpaperActionItems(row: row, placement: .tile)
        .environment(controller)
        .environment(\.locale, locale)
    }
    .accessibilityValue(Text(verbatim: accessibilityValue(marks: marks, checked: isChecked, rating: rating)))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { model.tileActivated(row.id) }
    .accessibilityAction(named: Text("Apply wallpaper")) { model.activate(row.id) }
    .accessibilityIdentifier("installed-tile-\(row.id)")
  }

  private func detailLine(kind: String, rating: Int?) -> String {
    var detail = kind
    if let rating { detail += " · \(rating) ★" }
    if let resolution = row.resolution { detail += " · " + PanelLocale.shared.catalogString(resolution) }
    return detail
  }

  private func accessibilityValue(marks: LibraryTileMarks, checked: Bool, rating: Int?) -> String {
    var words = marks.names
    if checked { words.append(L("Checked")) }
    if let rating { words.append(rating == 1 ? L("1 star") : L("\(rating) stars")) }
    if row.cover == .none { words.append(L("No preview image")) }
    if row.isActive { words.append(L("Assigned to target display")) }
    else if otherDisplayIDs.contains(row.id) { words.append(L("Other display")) }
    return words.joined(separator: ", ")
  }

  private func artTile(
    _ model: InstalledBrowserModel, chrome: LibraryTileChrome, checked isChecked: Bool, chosen isChosen: Bool,
    favorite isFavorite: Bool, arming isArming: Bool, marks: LibraryTileMarks, subtitle: String?
  ) -> some View {
    let isStrip = subtitle == nil
    return WallpaperTile(title: row.title, subtitle: subtitle, kind: row.kind.label, isSelected: isChosen,
                         artworkAspect: isStrip ? LibraryGridGeometry.stripAspect : LibraryGridGeometry.galleryAspect) {
      artwork(model, size: isStrip ? 140 : 240)
    }
    .emphasis(chrome.emphasis)
    .topLeadingBadge {
      // The pill and the check each hang alone from the corner. In a stack beside the check,
      // `ViewThatFits` settles on its narrowest choice whatever the room, which is how the word
      // "Active" went missing; alone in an overlay it is offered the tile's width and picks the
      // word whenever it fits. The pill sits in the corner and moves past the check only while it
      // shows.
      Color.clear
        .allowsHitTesting(false)
        .overlay(alignment: .topLeading) {
          activityPill
            .padding(.leading, chrome.pillLeadingInset)
            // The heart's corner stays clear: a narrow tile drops the word instead of covering it.
            .padding(.trailing, LibraryTileChrome.controlRoom)
        }
        .overlay(alignment: .topLeading) {
          if chrome.showsCheck || keepsHiddenControls {
            TileCheck(isOn: isChecked, isArming: isArming, title: row.title) {
              model.toggleChecked(row.id)
            }
            .opacity(chrome.showsCheck ? 1 : 0)
            .allowsHitTesting(chrome.showsCheck)
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: chrome.showsCheck)
    }
    .topTrailingBadge {
      if chrome.showsHeart || keepsHiddenControls {
        TileHeart(isOn: isFavorite, title: row.title, isBusy: isFavoriteBusy) {
          model.toggleFavorite(row.id)
        }
        .opacity(chrome.showsHeart ? 1 : 0)
        .allowsHitTesting(chrome.showsHeart)
      }
    }
    .bottomTrailingBadge { if !isStrip { markBadges(marks) } }
  }

  private func compactRow(
    _ model: InstalledBrowserModel, chrome: LibraryTileChrome, checked: Bool, chosen: Bool, favorite: Bool,
    arming: Bool, marks: LibraryTileMarks, detail: String
  ) -> some View {
    let palette = theme.surface
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    let focused = collectionTile?.isFocused == true
    let hovered = collectionTile?.isHovering == true
    return HStack(spacing: 9) {
      ZStack {
        artwork(model, size: 64)
          .frame(width: 62, height: 36)
          .background(palette.mediaWell.color)
          .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      }
      .overlay(alignment: .leading) {
        if chrome.showsCheck || keepsHiddenControls {
          TileCheck(isOn: checked, isArming: arming, title: row.title) { model.toggleChecked(row.id) }
            .opacity(chrome.showsCheck ? 1 : 0)
            .allowsHitTesting(chrome.showsCheck)
        }
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: row.title)
          .font(.panel(.sectionHeader))
          .foregroundStyle(chosen ? theme.accent.accent.color : palette.text.color)
          .help(Text(verbatim: row.title))
        Text(verbatim: detail)
          .font(.panel(.caption))
          .foregroundStyle(palette.muted.color)
      }
      .lineLimit(1)
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      markBadges(marks)
      activityPill
      Color.clear
        .frame(width: LibraryGridGeometry.controlSize, height: LibraryGridGeometry.controlSize)
        .overlay {
          if chrome.showsHeart || keepsHiddenControls {
            TileHeart(isOn: favorite, title: row.title, isBusy: isFavoriteBusy) { model.toggleFavorite(row.id) }
              .opacity(chrome.showsHeart ? 1 : 0)
              .allowsHitTesting(chrome.showsHeart)
          }
        }
    }
    .padding(.horizontal, LibraryGridGeometry.controlInset)
    .frame(maxHeight: .infinity)
    .background(chosen || checked ? palette.selected.color : hovered ? palette.hover.color : .clear, in: shape)
    .overlay {
      if checked || focused {
        shape.strokeBorder(checked ? theme.accent.primaryLine.color : theme.accent.focus.color,
                           lineWidth: checked ? 2 : 1)
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: "\(row.title), \(row.kind.label)"))
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  // MARK: Artwork

  /// The cover once its stamp is known, and the quiet placeholder until then and for a wallpaper
  /// with no preview; a tile that plays its animation draws it over the cover.
  private func artwork(_ model: InstalledBrowserModel, size: CGFloat) -> some View {
    // Crop the still and the moving image identically, so playback never changes the framing.
    let mode: ContentMode = model.viewMode == .displays ? .fit : .fill
    return ZStack {
      PanelImage(source: row.coverSource, pointSize: size, contentMode: mode)
      if LibraryTileChrome.showsPlaceholder(
        hasCover: row.coverSource != nil, hasApplyState: hasApplyState)
      {
        Image(systemName: "photo")
          .font(.system(size: 22, weight: .regular))
          .foregroundStyle(theme.surface.faint.color)
      }
      if let animation = model.playingAnimation(for: row.id) {
        AnimatedPreview(data: animation, isPlaying: true, contentMode: mode)
      }
      applyState
    }
  }

  private var hasApplyState: Bool {
    controller.applyingWallpaperID == row.id || controller.queuedApplyIDs.contains(row.id)
  }

  /// A status ring over the cover while the wallpaper is being applied, and a quiet one while its
  /// switch waits behind another. Neither takes clicks: waiting is progress, not an error, and it
  /// never blocks the tile.
  @ViewBuilder
  private var applyState: some View {
    if controller.applyingWallpaperID == row.id {
      ZStack {
        // Words straight on the picture: the stronger scrim keeps them readable on a bright one.
        theme.surface.scrimStrong.color
        VStack(spacing: 5) {
          ProgressRing(value: nil, lineWidth: 2.5).frame(width: 26, height: 26)
          Text("Applying").font(.panel(.badge))
        }
        .foregroundStyle(theme.surface.markGlyph.color)
      }
      .allowsHitTesting(false)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: L("Applying \(row.title)")))
      .accessibilityAddTraits(.updatesFrequently)
    } else if controller.queuedApplyIDs.contains(row.id) {
      ZStack {
        // The picture and the disc of a Steam Workshop tile's waiting ring.
        theme.surface.scrim.color
        Image(systemName: ApplyOffer.symbol)
          .font(.panel(.calloutStrong))
          .foregroundStyle(theme.surface.markGlyph.color)
          .frame(width: 30, height: 30)
          .background { ArtworkDisc() }
      }
      .allowsHitTesting(false)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: L("\(row.title) is waiting to be applied")))
    }
  }

  // MARK: Pills and marks

  /// Assignment is independent of playback. Displays and Now Playing show the actual state.
  @ViewBuilder
  private var activityPill: some View {
    if row.isActive {
      ViewThatFits(in: .horizontal) {
        CapsuleBadge(style: .accent) {
          Image(systemName: "display").font(.panel(.mark))
          Text("Assigned")
        }
        CapsuleBadge(style: .accent) {
          Image(systemName: "display").font(.panel(.mark))
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Assigned to target display"))
      .accessibilityIdentifier("installed-tile-active")
    } else if otherDisplayIDs.contains(row.id) {
      ViewThatFits(in: .horizontal) {
        CapsuleBadge(style: .overlay) { Text("Other display") }
        CapsuleBadge(style: .overlay) { Image(systemName: "display").font(.system(size: 9)) }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Other display"))
    }
  }

  @ViewBuilder
  private func markBadges(_ marks: LibraryTileMarks) -> some View {
    if marks.isApproved || marks.hasUpdate {
      HStack(spacing: 4) {
        if marks.isApproved { TileMarkChip(.approved) }
        if marks.hasUpdate { TileMarkChip(.update) }
      }
    }
  }

  // MARK: Interaction

  private var isFavoriteBusy: Bool {
    controller.isBusy(PanelActionCoordinator.key("favorite", id: row.id))
  }

  /// A click: the keys held are the keyboard's own state, since no SwiftUI gesture says them.
  private func click(_ model: InstalledBrowserModel) {
    model.tileClicked(row.id, modifiers: NSEvent.modifierFlags)
  }
}

// MARK: - Tile controls

/// A round control over artwork: a dark glass disc with a white glyph, or a white disc with a
/// coloured one when it is on.
private struct TileDisc: View {
  let systemImage: String
  var isOn = false
  var onColor: Color

  @Environment(\.panelTheme) private var theme

  var body: some View {
    let surface = theme.surface
    Image(systemName: systemImage)
      .font(.system(size: 12, weight: .bold))
      .foregroundStyle(isOn ? onColor : surface.markGlyph.color)
      .frame(width: LibraryGridGeometry.controlSize, height: LibraryGridGeometry.controlSize)
      .background(isOn ? surface.markGlyph.color.opacity(0.94) : surface.controlFill.color, in: Circle())
      .overlay { Circle().strokeBorder(isOn ? .clear : surface.controlRim.color, lineWidth: 0.75) }
      .contentShape(Circle())
  }
}

/// A button whose pressed state dims it, which a plain style would not show over artwork.
private struct DiscButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
  }
}

/// The check that ticks a tile for a batch action. While a hold on the tile is arming it fills with
/// the accent over the hold, so the tile is seen to be about to be ticked.
struct TileCheck: View {
  let isOn: Bool
  let isArming: Bool
  let title: String
  let action: () -> Void

  @Environment(\.panelTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let isFilled = isOn || isArming
    Button(action: action) {
      // An unticked check is a hollow ring, as in Photos; the mark appears once it is ticked.
      Image(systemName: LibraryTileChrome.checkSymbol)
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(theme.accent.onPrimary.color)
        .opacity(isOn ? 1 : 0)
        .frame(width: LibraryGridGeometry.controlSize, height: LibraryGridGeometry.controlSize)
        .background {
          ZStack {
            Circle().fill(theme.surface.controlFill.color)
            // The hold's 350 ms, as long as the tile takes to sink in; a ticked check is full.
            Circle().fill(theme.accent.primary.color)
              .scaleEffect(isFilled ? 1 : 0.01)
              .animation(
                isOn || reduceMotion ? nil : .easeIn(duration: 0.35), value: isFilled)
          }
        }
        .overlay {
          Circle().strokeBorder(
            theme.surface.markGlyph.color.opacity(isFilled ? 0 : 0.7), lineWidth: 1.25)
        }
        .contentShape(Circle())
    }
    .buttonStyle(DiscButtonStyle())
    .help(L("Click to select, or drag from here across other tiles to select them too."))
    .accessibilityLabel(Text(verbatim: isOn ? L("Deselect: \(title)") : L("Select: \(title)")))
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

/// The heart that makes a wallpaper a favorite. It rests as a filled heart on a favorite and shows
/// itself, outlined, only for a tile that is hovered or focused.
struct TileHeart: View {
  let isOn: Bool
  let title: String
  let isBusy: Bool
  let action: () -> Void

  @Environment(\.panelTheme) private var theme

  var body: some View {
    Button(action: action) {
      TileDisc(
        systemImage: isOn ? "heart.fill" : "heart", isOn: isOn, onColor: theme.surface.heart.color)
    }
    .buttonStyle(DiscButtonStyle())
    .disabled(isBusy)
    .help(isOn ? L("Remove favorite: \(title)") : L("Add favorite: \(title)"))
    .accessibilityLabel(
      Text(verbatim: isOn ? L("Remove favorite: \(title)") : L("Add favorite: \(title)")))
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}
