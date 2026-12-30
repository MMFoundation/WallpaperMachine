import SwiftUI

/// What the playlist rows edit: a display's playlist in Settings, or a saved one on the Playlists page.
struct PlaylistEditTarget {
  let id: String
  let title: String
  var isSavedPlan = false
  let edit: @MainActor (PlaylistEdit) async throws -> Void

  /// A saved plan and a display can both be edited in one window. Their unfinished
  /// minute fields and pending actions must be independent.
  var intervalID: String { isSavedPlan ? "plan:\(id)" : id }

  @MainActor static func display(_ id: String, title: String = "", controller: PanelController) -> Self {
    .init(id: id, title: title) { try await controller.editPlaylist($0, display: id) }
  }

  @MainActor static func plan(_ id: String, title: String, controller: PanelController) -> Self {
    .init(id: id, title: title, isSavedPlan: true) { try await controller.editPlaylist(id, by: $0) }
  }
}

/// Filter rows for a Smart Dynamic Playlist (`PlaylistSource.smart`).
/// Every change updates the playlist's `SmartPlaylistQuery` through `target`,
/// with live candidate counts evaluated strictly in memory.
struct PlaylistSmartRows: View {
  let target: PlaylistEditTarget
  let query: SmartPlaylistQuery
  let off: Bool
  let forced: Bool

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @State private var requiredTagInput = ""
  @State private var excludedTagInput = ""

  var body: some View {
    let name = { (title: LocalizedStringResource) in
      L("\(controller.settings.text(title)) for \(target.title)")
    }

    // Wallpaper types
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartTypes, forced: forced, identity: target.id,
      labelsControl: false, stacked: true
    ) {
      TagFlow(spacing: 6) {
        ForEach(SmartWallpaperType.allCases, id: \.self) { type in
          let selected = query.types.contains(type)
          Button {
            updateQuery(.toggleType(type), detail: "smartTypes")
          } label: {
            Text(verbatim: SmartPlaylistFormatting.typeTitle(type))
              .font(.panel(.controlSmall))
              .foregroundStyle(selected ? theme.accent.onPrimary.color : theme.surface.tagInk.color)
              .padding(.horizontal, 10)
              .padding(.vertical, 4)
              .background(
                selected ? theme.accent.primary.color : theme.surface.badge.color,
                in: Capsule()
              )
          }
          .buttonStyle(.plain)
          .disabled(off)
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    // Required tags
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartRequiredTags, forced: forced, identity: target.id,
      labelsControl: false, stacked: true
    ) {
      tagEditor(
        tags: query.requiredTags,
        input: $requiredTagInput,
        placeholder: L("Add tag…"),
        detail: "smartRequiredTags",
        excludedStyle: false
      )
    }

    // Excluded tags
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartExcludedTags, forced: forced, identity: target.id,
      labelsControl: false, stacked: true
    ) {
      tagEditor(
        tags: query.excludedTags,
        input: $excludedTagInput,
        placeholder: L("Exclude tag…"),
        detail: "smartExcludedTags",
        excludedStyle: true
      )
    }

    // Minimum star rating
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartRating, forced: forced, identity: target.id,
      controlLabel: name(DisplaysSettingsSection.playlistSmartRating.title)
    ) {
      let selection = Binding<Int>(
        get: { query.minimumRating ?? 0 },
        set: { value in
          let rating: Int? = value == 0 ? nil : value
          updateQuery(.minimumRating(rating), detail: "smartRating")
        })
      DisplaysTitleMenu(
        selection: selection,
        title: SmartPlaylistFormatting.minimumRatingTitle(query.minimumRating),
        width: 160
      ) {
        Text("Any").tag(0)
        ForEach(1...5, id: \.self) { stars in
          Text(verbatim: SmartPlaylistFormatting.minimumRatingTitle(stars)).tag(stars)
        }
      }
      .disabled(off)
    }

    // Maximum energy level
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartEnergy, forced: forced, identity: target.id,
      controlLabel: name(DisplaysSettingsSection.playlistSmartEnergy.title)
    ) {
      let selection = Binding<String>(
        get: { query.maximumEnergy?.rawValue ?? "" },
        set: { raw in
          let level = raw.isEmpty ? nil : EnergyLevel(rawValue: raw)
          updateQuery(.maximumEnergy(level), detail: "smartEnergy")
        })
      DisplaysTitleMenu(
        selection: selection,
        title: SmartPlaylistFormatting.maximumEnergyTitle(query.maximumEnergy),
        width: 160
      ) {
        Text("Any").tag("")
        Text("Low only").tag(EnergyLevel.low.rawValue)
        Text("Low & Medium").tag(EnergyLevel.medium.rawValue)
      }
      .disabled(off)
    }

    // Favorites only
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartFavorites, forced: forced, identity: target.id,
      controlLabel: name(DisplaysSettingsSection.playlistSmartFavorites.title)
    ) {
      Toggle(
        noLabel,
        isOn: Binding(
          get: { query.favoritesOnly },
          set: { value in updateQuery(.favoritesOnly(value), detail: "smartFavorites") })
      )
      .toggleStyle(.switch)
      .labelsHidden()
      .disabled(off)
    }

    // Exclude mature
    DisplaysRow(
      item: DisplaysSettingsSection.playlistSmartExcludeMature, forced: forced, identity: target.id,
      controlLabel: name(DisplaysSettingsSection.playlistSmartExcludeMature.title)
    ) {
      Toggle(
        noLabel,
        isOn: Binding(
          get: { query.excludeMature },
          set: { value in updateQuery(.excludeMature(value), detail: "smartExcludeMature") })
      )
      .toggleStyle(.switch)
      .labelsHidden()
      .disabled(off)
    }
  }

  private func tagEditor(
    tags: [String],
    input: Binding<String>,
    placeholder: String,
    detail: String,
    excludedStyle: Bool
  ) -> some View {
    let trimmed = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let submit = {
      let value = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard SmartPlaylistQuery.normalizedTags([value]).first == value, tags.count < SmartPlaylistQuery.maximumTags
      else { return }
      input.wrappedValue = ""
      updateQuery(.tag(value, excluded: excludedStyle, add: true), detail: detail)
    }
    return VStack(alignment: .leading, spacing: 8) {
      if !tags.isEmpty {
        TagFlow(spacing: 6) {
          ForEach(tags, id: \.self) { tag in
            HStack(spacing: 4) {
              Text(verbatim: tag)
                .font(.panel(.controlSmall))
                .foregroundStyle(excludedStyle ? theme.surface.danger.color : theme.surface.tagInk.color)
                .strikethrough(excludedStyle)
                .lineLimit(1)
              Button {
                updateQuery(.tag(tag, excluded: excludedStyle, add: false), detail: detail)
              } label: {
                Image(systemName: "xmark")
                  .font(.panel(.mark))
                  .foregroundStyle(theme.surface.muted.color)
              }
              .buttonStyle(.plain)
              .disabled(off)
              .accessibilityLabel(Text(verbatim: L("Remove tag \(tag)")))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
              excludedStyle ? theme.surface.danger.color.opacity(0.14) : theme.surface.badge.color,
              in: Capsule()
            )
          }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: 6) {
        TextField(placeholder, text: input, prompt: Text(verbatim: placeholder))
          .textFieldStyle(.roundedBorder)
          .controlSize(.small)
          .frame(minWidth: 0, maxWidth: .infinity)
          .disabled(off)
          .onSubmit(submit)
          .accessibilityLabel(Text(verbatim: placeholder))
        Button("Add", action: submit)
          .buttonStyle(.panelSecondary(size: .small))
          .disabled(off || SmartPlaylistQuery.normalizedTags([trimmed]).isEmpty || tags.count >= SmartPlaylistQuery.maximumTags)
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }

  private func updateQuery(_ edit: SmartFilterEdit, detail: String) {
    controller.launch(
      PanelActionCoordinator.key("playlistSetting", id: target.intervalID, detail: detail),
      policy: .latestWins
    ) { [target] in
      try await target.edit(.smartFilter(edit))
    }
  }
}
