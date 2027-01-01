import SwiftUI

extension LibraryViewMode {
  @MainActor var title: String {
    switch self {
    case .gallery: L("Gallery")
    case .preview: L("Preview")
    case .displays: L("Displays")
    }
  }

  var symbol: String {
    switch self {
    case .gallery: "square.grid.2x2"
    case .preview: "photo.on.rectangle"
    case .displays: "display.2"
    }
  }
}

/// The three presentations and the action that takes exactly the results in their current order.
/// Filters, selection controls and the full-scope rotation remain available in every presentation.
struct InstalledViewBar: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @FocusState private var focus: LibraryViewMode?

  var body: some View {
    let model = controller.library
    let count = model.visibleIDs.count
    ViewThatFits(in: .horizontal) {
      line(model, count: count, showLabels: true, personal: true)
      line(model, count: count, showLabels: true, personal: false)
      line(model, count: count, showLabels: false, personal: false)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 6)
  }

  private func line(_ model: InstalledBrowserModel, count: Int, showLabels: Bool, personal: Bool) -> some View {
    HStack(spacing: 10) {
      HStack(spacing: 2) {
        ForEach(LibraryViewMode.allCases, id: \.self) { mode in
          let selected = model.viewMode == mode
          Button { model.setViewMode(mode) } label: {
            HStack(spacing: 6) {
              Image(systemName: mode.symbol)
                .frame(width: 16)
                .accessibilityHidden(true)
              if showLabels { Text(verbatim: mode.title) }
            }
            .font(.panel(.label))
            .foregroundStyle(selected ? theme.accent.accent.color : theme.surface.muted.color)
            .lineLimit(1)
            .padding(.horizontal, showLabels ? 10 : 7)
            .frame(minHeight: 28)
            .background {
              if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .fill(theme.surface.segmentSelected.color)
                  .overlay {
                    if contrast == .increased {
                      RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.accent.focus.color, lineWidth: 1.5)
                    }
                  }
                  .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .settingsRadioKeys(mode, in: LibraryViewMode.allCases, focus: $focus) { model.setViewMode($0) }
          .accessibilityLabel(Text(verbatim: mode.title))
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityIdentifier("library-mode-\(mode.rawValue)")
          .help(mode.title)
        }
      }
      .padding(3)
      .background(theme.surface.well.color, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
      .fixedSize()
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text("Library view"))
      .accessibilityIdentifier("library-view")
      if personal {
        LibraryPersonalFilters()
          .fixedSize()
      }
      Spacer(minLength: 0)
      Button {
        model.makePlaylistFromResults()
      } label: {
        Label {
          Text("Make playlist (\(count))").monospacedDigit().lineLimit(1)
        } icon: {
          Image(systemName: "text.badge.plus")
        }
      }
      .buttonStyle(.panelCardLink)
      .disabled(count == 0 || controller.isBusy(PanelActionCoordinator.key("playlistCreate")))
      .help(L("Make a playlist from the results in this order"))
      .accessibilityIdentifier("library-create-results-playlist")
    }
  }
}

/// Personal labels never become Workshop tags or builtin flags, even when spelled the same.
struct LibraryPersonalFilters: View {
  var stacked = false
  @Environment(PanelController.self) private var controller

  var body: some View {
    let model = controller.library
    let selected = model.filter.personalTags ?? []
    let rating = model.filter.minimumRating
    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
    layout {
      Menu {
        ForEach(model.availablePersonalTags, id: \.self) { tag in
          Toggle(isOn: Binding(get: { model.filter.requiresPersonalTag(tag) }, set: { model.setPersonalTag(tag, $0) })) {
            Text(verbatim: tag)
          }
        }
      } label: {
        HStack(spacing: 4) {
          Label("My tags", systemImage: "tag")
          PanelMenuChevron()
        }
      }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonStyle(.panelCapsule(isActive: !selected.isEmpty))
      .disabled(model.availablePersonalTags.isEmpty)
      .accessibilityValue(Text(verbatim: selected.joined(separator: ", ")))
      .accessibilityIdentifier("library-personal-tags")
      Menu {
        Picker("Filter by personal rating", selection: Binding(
          get: { model.filter.minimumRating ?? 0 },
          set: { model.setMinimumRating($0 == 0 ? nil : $0) }
        )) {
          Text("Any").tag(0)
          ForEach(1...5, id: \.self) { value in
            Text(verbatim: SmartPlaylistFormatting.minimumRatingTitle(value)).tag(value)
          }
        }
        .pickerStyle(.inline)
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "star").accessibilityHidden(true)
          Text(verbatim: rating.map { SmartPlaylistFormatting.minimumRatingTitle($0) } ?? L("Rating"))
            .lineLimit(1)
          PanelMenuChevron()
        }
      }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonStyle(.panelCapsule(isActive: rating != nil))
      .accessibilityLabel(Text("Filter by personal rating"))
      .accessibilityValue(Text(verbatim: SmartPlaylistFormatting.minimumRatingTitle(rating)))
      .accessibilityIdentifier("library-minimum-rating")
    }
  }
}

struct InstalledRevealBar: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let model = controller.library
    if model.isRevealing || model.inspectedOutsideResults {
      HStack(spacing: 8) {
        if model.isRevealing {
          Button {
            model.returnToResults()
          } label: {
            Label("Return to results", systemImage: "arrow.backward")
          }
          .accessibilityIdentifier("library-return-results")
        } else if let id = controller.selectedWallpaperID, let row = controller.libraryRow(id: id) {
          Text(verbatim: row.title)
            .font(.panel(.calloutStrong))
            .lineLimit(1)
            .layoutPriority(-1)
          Text("Outside the current results")
            .font(.panel(.callout))
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Button("Reveal") { model.revealInGallery([id]) }
            .fixedSize()
            .accessibilityIdentifier("library-reveal-inspected")
        }
      }
      .buttonStyle(.panelCardLink)
      .foregroundStyle(theme.surface.text.color)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(theme.accent.accent.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .padding(.horizontal, 20)
      .padding(.bottom, 4)
    }
  }
}
