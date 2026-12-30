import SwiftUI

/// One read-only assignment summary per monitor. Choosing a card changes the target used
/// by Apply. It does not select the display's wallpaper, change its settings or retry a failure.
struct InstalledDisplays: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let displays = summaries
    if !displays.isEmpty {
      GeometryReader { proxy in
        let columns = max(1, min(displays.count, Int((proxy.size.width + 10) / 226)))
        let width = min(360, max(0, (proxy.size.width + 10) / CGFloat(columns) - 10))
        ScrollViewReader { scroller in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
              ForEach(displays) { display in
                screen(display, among: displays)
                  .frame(width: width)
                  .id(display.id)
              }
            }
          }
          .onChange(of: controller.targetDisplayID, initial: true) { _, target in
            scroller.scrollTo(target, anchor: .center)
          }
        }
      }
      .frame(height: 82)
      .padding(.horizontal, 20)
      .padding(.vertical, 4)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text("Choose a display"))
      .accessibilityIdentifier("library-monitors")
    }
  }

  /// Keep the target visible through a physical disconnect. The user decides where to
  /// redirect later actions, including any pending edits for the old display.
  private var summaries: [TargetDisplayOption] {
    var displays = controller.targetDisplays
    let target = controller.targetDisplayID
    if !target.isEmpty, !displays.contains(where: { $0.id == target }) {
      displays.append(TargetDisplayOption(
        id: target, title: L("Target display"), isEnabled: false, isMirror: false, wallpaperID: nil))
    }
    return displays
  }

  private func screen(_ display: TargetDisplayOption, among displays: [TargetDisplayOption]) -> some View {
    let state = controller.displayPlayback(for: display.id)
    let selected = display.id == controller.targetDisplayID
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let assigned = display.wallpaperTitle ?? display.wallpaperID ?? L("No wallpaper")
    let status = display.isMirror ? state.detail ?? state.status : state.status
    let summary = [display.fullLabel, assigned, state.status, state.detail].compactMap { $0 }.joined(separator: "\n")
    return Button {
      controller.shell.setTarget(display.id)
    } label: {
      HStack(spacing: 10) {
        monitor(display)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: display.shortLabel(among: displays))
            .font(.panel(.sectionHeader))
            .foregroundStyle(theme.surface.text.color)
          Text(verbatim: assigned)
            .font(.panel(.callout))
            .foregroundStyle(theme.surface.muted.color)
          Label { Text(verbatim: status) } icon: { Image(systemName: state.symbol) }
            .font(.panel(.controlSmall))
            .foregroundStyle(selected ? theme.accent.accent.color : theme.surface.tagInk.color)
        }
        .lineLimit(1)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, 12)
      .frame(height: 80)
      .background(selected ? theme.surface.raised.color : theme.surface.card.color, in: shape)
      .overlay {
        shape.strokeBorder(
          selected ? theme.accent.focus.color : contrast == .increased ? theme.surface.muted.color : theme.surface.line.color,
          lineWidth: selected ? 2 : 1)
      }
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .disabled(!display.isSelectable || !state.isSelectable || controller.isStoreBusy)
    .help(summary)
    .accessibilityLabel(Text(verbatim: display.fullLabel))
    .accessibilityValue(Text(verbatim: [assigned, state.status, state.detail].compactMap { $0 }.joined(separator: ", ")))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("library-monitor-\(display.id)")
  }

  private func monitor(_ display: TargetDisplayOption) -> some View {
    let cover = display.wallpaperID.flatMap { controller.libraryRow(id: $0)?.coverSource }
    return VStack(spacing: 0) {
      ZStack {
        theme.surface.mediaWell.color
        if let cover {
          PanelImage(source: cover, pointSize: 74, contentMode: .fit)
        } else {
          Image(systemName: "display")
            .foregroundStyle(theme.surface.faint.color)
        }
      }
      .frame(width: 72, height: 42)
      .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .strokeBorder(theme.surface.markFill.color, lineWidth: 2)
      }
      Rectangle().fill(theme.surface.muted.color).frame(width: 9, height: 4)
      Capsule().fill(theme.surface.muted.color).frame(width: 21, height: 2)
    }
    .accessibilityHidden(true)
  }
}
