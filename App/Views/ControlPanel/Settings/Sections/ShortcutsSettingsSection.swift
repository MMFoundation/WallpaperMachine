import SwiftUI

/// Settings › Keyboard shortcuts: the shortcuts that work in any app, recorded by pressing the
/// keys, Presentation Mode options, display layout shortcuts, and what the Shortcuts app and links can do.
struct ShortcutsSettingsSection: View {
  // The card has no title of its own: the page's header already says "Keyboard shortcuts". The
  // words stay searchable as a keyword of every row, which a group title used to give them.
  private static let hotkeys = SettingsItem.Group("hotkeys")
  private static let presentation = SettingsItem.Group("presentation", title: "Presentation mode")
  private static let layoutHotkeys = SettingsItem.Group("layout-hotkeys", title: "Display layout shortcuts")
  private static let automation = SettingsItem.Group("automation")

  private static let recordWords: [LocalizedStringResource] = [
    "Keyboard shortcuts", "Add keyboard shortcut", "Not set", "Record…", "Change…", "Clear", "Press the new shortcut…",
  ]

  static let togglePlayback = SettingsItem(
    id: "shortcuts.toggle-playback", section: .shortcuts, group: hotkeys,
    title: "Play or pause wallpapers", keywords: recordWords)
  static let toggleMute = SettingsItem(
    id: "shortcuts.toggle-mute", section: .shortcuts, group: hotkeys,
    title: "Mute or unmute wallpapers", keywords: recordWords)
  static let previousWallpaper = SettingsItem(
    id: "shortcuts.previous-wallpaper", section: .shortcuts, group: hotkeys,
    title: "Previous wallpaper", keywords: recordWords)
  static let nextWallpaper = SettingsItem(
    id: "shortcuts.next-wallpaper", section: .shortcuts, group: hotkeys, title: "Next wallpaper",
    keywords: recordWords)
  static let randomWallpaper = SettingsItem(
    id: "shortcuts.random-wallpaper", section: .shortcuts, group: hotkeys,
    title: "Random wallpaper", keywords: recordWords)
  static let openControlPanel = SettingsItem(
    id: "shortcuts.open-control-panel", section: .shortcuts, group: hotkeys,
    title: "Open the control panel", keywords: recordWords)
  static let toggleDesktopWidgets = SettingsItem(
    id: "shortcuts.toggle-desktop-widgets", section: .shortcuts, group: hotkeys,
    title: "Toggle desktop widgets", keywords: recordWords)
  static let toggleDesktopIcons = SettingsItem(
    id: "shortcuts.toggle-desktop-icons", section: .shortcuts, group: hotkeys,
    title: "Toggle desktop icons", keywords: recordWords)
  static let togglePresentationMode = SettingsItem(
    id: "shortcuts.toggle-presentation-mode", section: .shortcuts, group: hotkeys,
    title: "Presentation mode", keywords: recordWords)
  static let showCarousel = SettingsItem(
    id: "shortcuts.show-carousel", section: .shortcuts, group: hotkeys,
    title: "Wallpaper carousel", keywords: recordWords)
  static let footnote = SettingsItem(
    id: "shortcuts.footnote", section: .shortcuts, group: hotkeys, title: "Keyboard shortcuts",
    note:
      "They work whichever app is in front. Hold ⌘, ⌥ or ⌃ with the key; F13 to F20 work alone. No permission is needed."
  )
  static let presentationHideIcons = SettingsItem(
    id: "shortcuts.presentation-hide-icons", section: .shortcuts, group: presentation,
    title: "Also hide desktop icons (restarts Finder)",
    note:
      "By default, presentation mode pauses and mutes wallpapers and hides desktop widgets. Enabling this option also hides Finder’s desktop icons and restarts Finder when entering or leaving presentation mode.")
  static let iconRecovery = SettingsItem(
    id: "shortcuts.icon-recovery", section: .shortcuts, group: presentation,
    title: "Presentation mode left desktop icons hidden.",
    note: "Restoring icons restarts Finder. You can also keep them hidden.",
    keywords: ["Restore desktop icons and restart Finder", "Keep hidden"])
  static let layoutShortcutsItem = SettingsItem(
    id: "shortcuts.display-layout-shortcuts", section: .shortcuts, group: layoutHotkeys,
    title: "Display layout shortcuts",
    note: "Apply a saved display layout with a global keyboard shortcut.",
    keywords: recordWords)
  static let links = SettingsItem(
    id: "shortcuts.links", section: .shortcuts, group: automation, title: "Shortcuts app and links")

  static let items = [
    togglePlayback, toggleMute, previousWallpaper, nextWallpaper, randomWallpaper, openControlPanel,
    toggleDesktopWidgets, toggleDesktopIcons, togglePresentationMode, showCarousel,
    footnote, presentationHideIcons, iconRecovery, layoutShortcutsItem, links,
  ]

  static func unofferedItems(_ controller: PanelController) -> Set<String> {
    _ = controller.revisions.displayLayouts
    var hidden = Set<String>()
    if !controller.hasPendingIconRecovery { hidden.insert(iconRecovery.id) }
    if controller.displayLayouts.layouts.isEmpty { hidden.insert(layoutShortcutsItem.id) }
    return hidden
  }

  /// The item of a shortcut's row.
  static func item(for action: HotKeyAction) -> SettingsItem {
    switch action {
    case .togglePlayback: togglePlayback
    case .toggleMute: toggleMute
    case .previousWallpaper: previousWallpaper
    case .nextWallpaper: nextWallpaper
    case .randomWallpaper: randomWallpaper
    case .openControlPanel: openControlPanel
    case .toggleDesktopWidgets: toggleDesktopWidgets
    case .toggleDesktopIcons: toggleDesktopIcons
    case .togglePresentationMode: togglePresentationMode
    case .showCarousel: showCarousel
    }
  }

  @Environment(PanelController.self) private var controller
  @State private var recorder = ShortcutsRecorderModel()
  @FocusState private var focus: ShortcutsRecorderModel.Slot?

  var body: some View {
    let layoutRows = controller.displayLayoutHotKeyRows
    SettingsPage(.shortcuts) {
      SettingsGroup(Self.hotkeys, in: .shortcuts) {
        ForEach(controller.hotKeyRows) { row in
          ShortcutsRow(
            owner: .action(row.action), title: row.title, shortcuts: row.shortcuts, error: row.error,
            recorder: recorder, focus: $focus)
            .accessibilityIdentifier("hotkey-\(row.action.rawValue)")
        }
        DisplaysItemNote(item: Self.footnote)
      }
      SettingsGroup(Self.presentation, in: .shortcuts) {
        if controller.hasPendingIconRecovery && controller.settings.search.shows(Self.iconRecovery) {
          VStack(alignment: .leading, spacing: 8) {
            Label(controller.settings.text(Self.iconRecovery.title), systemImage: "desktopcomputer.trianglebadge.exclamationmark")
              .font(.panel(.sectionHeader))
            if let note = Self.iconRecovery.note {
              Text(verbatim: controller.settings.text(note))
                .font(.panel(.callout))
                .fixedSize(horizontal: false, vertical: true)
            }
            TagFlow(spacing: 8) {
              Button("Restore desktop icons and restart Finder") { resolveHiddenIcons(restore: true) }
                .buttonStyle(.panelSecondary(size: .compact))
                .accessibilityIdentifier("presentation-restore-icons")
              Button("Keep hidden") { resolveHiddenIcons(restore: false) }
                .buttonStyle(.panelCardLink)
                .accessibilityIdentifier("presentation-keep-hidden")
            }
          }
          .padding(12)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier(Self.iconRecovery.id)
        }
        DisplaysRow(item: Self.presentationHideIcons) {
          Toggle(
            noLabel,
            isOn: Binding(
              get: { controller.presentationHidesDesktopIcons },
              set: { enabled in
                controller.launch(PanelActionCoordinator.key("presentationHideIcons")) {
                  try await controller.setPresentationHidesDesktopIcons(enabled)
                }
              })
          )
          .labelsHidden()
          .toggleStyle(.switch)
          .accessibilityIdentifier("shortcuts.presentation-hide-icons.toggle")
        }
      }
      if !layoutRows.isEmpty {
        SettingsGroup(Self.layoutHotkeys, in: .shortcuts) {
          DisplaysItemNote(item: Self.layoutShortcutsItem)
          ForEach(layoutRows) { row in
            ShortcutsRow(
              owner: .layout(row.layoutID), title: row.name, shortcuts: row.shortcuts, error: row.error,
              recorder: recorder, focus: $focus)
              .accessibilityIdentifier("hotkey-layout-\(row.layoutID)")
          }
        }
      }
      SettingsGroup(Self.automation, in: .shortcuts) {
        SettingsDisclosure(Self.links) { ShortcutsLinksContent() }
      }
    }
    // Row buttons share one size across Settings.
    .controlSize(.small)
    // The prompt is a status the page reads out as the row starts recording.
    .announcesChanges(of: recorder.recording != nil ? L("Press the new shortcut…") : nil)
    .onAppear { recorder.controller = controller }
    // A recording belongs to the page: leaving it, or the window losing focus, ends it.
    .onDisappear { recorder.end() }
    .onChange(of: recorder.focus) { _, slot in
      guard let slot else { return }
      focus = slot
      recorder.consumeFocus()
    }
  }

  private func resolveHiddenIcons(restore: Bool) {
    controller.launch(PanelActionCoordinator.key("resolveIconRecovery")) {
      try controller.resolveIconRecovery(restore: restore)
    }
  }
}

/// A command or display layout has one title, with an editable line for each combination.
private struct ShortcutsRow: View {
  typealias Slot = ShortcutsRecorderModel.Slot
  let owner: HotKeyOwner
  let title: String
  let shortcuts: [String]
  let error: String?
  let recorder: ShortcutsRecorderModel
  var focus: FocusState<Slot?>.Binding

  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  private var item: SettingsItem {
    switch owner {
    case .action(let action): ShortcutsSettingsSection.item(for: action)
    case .layout: ShortcutsSettingsSection.layoutShortcutsItem
    }
  }

  private var layoutID: String? {
    if case .layout(let id) = owner { return id }
    return nil
  }

  var body: some View {
    let next = Slot(owner: owner, index: shortcuts.count)
    DisplaysRow(
      item: item, title: title, note: "", alert: error, identity: layoutID,
      controlLabel: title, labelsControl: false
    ) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .trailing, spacing: 6) {
          ForEach(shortcuts.indices, id: \.self) { index in
            let slot = Slot(owner: owner, index: index)
            HStack(spacing: 8) {
              if recorder.recording == slot {
                prompt(slot)
                clearSlot
              } else {
                keycap(shortcuts[index])
                recordButton("Change…", slot: slot)
                Button { clear(at: index) } label: { slotTitle("Clear") }
                  .buttonStyle(.panelSecondary(size: .small))
              }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: shortcuts[index]))
          }
          if recorder.recording == next {
            HStack(spacing: 8) {
              prompt(next)
              clearSlot
            }
          } else if shortcuts.isEmpty {
            HStack(spacing: 8) {
              Text("Not set").font(.panel(.callout)).foregroundStyle(theme.surface.muted.color)
              recordButton("Record…", slot: next)
              clearSlot
            }
          }
        }
        if !shortcuts.isEmpty && recorder.recording != next {
          addButton(next).focused(focus, equals: next)
        } else {
          addButton(next).hidden().accessibilityHidden(true)
        }
      }
      .disabled(controller.isBusy(owner.setKey) || controller.isBusy(owner.clearKey))
    }
    .announcesChanges(of: error)
  }

  // Reserve the same columns before and after a recording.
  private var clearSlot: some View {
    Button {} label: { slotTitle("Clear") }
      .buttonStyle(.panelSecondary(size: .small))
      .hidden()
      .accessibilityHidden(true)
  }

  private func addButton(_ slot: Slot) -> some View {
    Button { recorder.begin(slot) } label: {
      Image(systemName: "plus").frame(width: 16, height: 16)
    }
    .buttonStyle(.panelSecondary(size: .small))
    .help(L("Add keyboard shortcut"))
    .accessibilityLabel(Text("Add keyboard shortcut"))
  }

  private func recordButton(_ title: LocalizedStringKey, slot: Slot) -> some View {
    Button { recorder.begin(slot) } label: { slotTitle(title) }
      .buttonStyle(.panelSecondary(size: .small))
      .focused(focus, equals: slot)
  }

  private func prompt(_ slot: Slot) -> some View {
    HStack(spacing: 8) {
      Text("Press the new shortcut…")
        .font(.panel(.callout))
        .foregroundStyle(theme.accent.accent.color)
      Button { recorder.cancel() } label: { slotTitle("Cancel") }
        .buttonStyle(.panelSecondary(size: .small))
        .focused(focus, equals: slot)
    }
  }

  private func slotTitle(_ title: LocalizedStringKey) -> some View {
    Text(title).frame(minWidth: 52)
  }

  private func keycap(_ shortcut: String) -> some View {
    Text(verbatim: shortcut)
      .font(.panel(.callout).weight(.medium))
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(theme.surface.well.color, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .strokeBorder(theme.surface.divider.color, lineWidth: 0.5)
      }
      .accessibilityLabel(Text(verbatim: shortcut))
  }

  private func clear(at index: Int) {
    controller.launch(owner.clearKey) {
      switch owner {
      case .action(let action): try await controller.clearHotKey(action, at: index)
      case .layout(let layoutID): try await controller.clearLayoutHotKey(layoutID, at: index)
      }
    }
  }
}

/// The Shortcuts app and links disclosure: what the actions do and the links that run them.
private struct ShortcutsLinksContent: View {
  @Environment(\.panelTheme) private var theme

  /// The links, written out; an id stands for the id of a wallpaper, saved playlist, preset or layout.
  private static let links = [
    "wallpapermachine://toggle", "wallpapermachine://play", "wallpapermachine://pause",
    "wallpapermachine://mute", "wallpapermachine://unmute", "wallpapermachine://togglemute",
    "wallpapermachine://next", "wallpapermachine://previous", "wallpapermachine://random",
    "wallpapermachine://random?from=favorites", "wallpapermachine://random?collection=…",
    "wallpapermachine://apply?id=…",
    "wallpapermachine://apply?id=…&display=all", "wallpapermachine://playlist?id=…",
    "wallpapermachine://preset?id=…", "wallpapermachine://layout?id=…",
    "wallpapermachine://open?page=settings",
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(
        "The Shortcuts app can control playback, mute or unmute wallpapers, go to the previous or next wallpaper, apply a wallpaper, saved playlist or property preset, and open this window. Siri and Spotlight can run these actions too."
      )
      Text(
        "Apply Display Layout restores a saved arrangement across its displays. Choose the layout by name in Shortcuts, or use its saved id in a layout link."
      )
      Text(
        "Random Wallpaper changes a display to a wallpaper other than the one it shows, and goes through all of them before it repeats one. It can draw from your favorites only: choose Favorites in Shortcuts, or use from=favorites in a link."
      )
      Text(
        "Shortcuts also supports querying the current wallpaper, finding installed wallpapers, adjusting volume, toggling favorites, desktop widgets, desktop icons or presentation mode, and picking a random wallpaper from a collection (also via collection= in a random link). Desktop icons and presentation mode are never available through links."
      )
      Text(
        "Links can run the same actions. Wallpaper and playlist actions accept display= for a specific screen; otherwise they use the target display. An apply link also accepts display=all, and Apply Wallpaper has an On all displays option, to use every display at once. Property presets affect their wallpaper on every display. Choose saved items by name in Shortcuts."
      )
      VStack(alignment: .leading, spacing: 3) {
        ForEach(Self.links, id: \.self) { link in
          Text(verbatim: link)
            .font(.system(size: 11.5, design: .monospaced))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(theme.surface.well.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .font(.system(size: 12))
    .foregroundStyle(theme.surface.muted.color)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }
}
