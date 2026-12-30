import SwiftUI

extension ShellLayout {
  /// Allocate from the window inwards. Only the rendering is constrained; an
  /// inspector previously dragged wide recovers its preferred width on resize.
  struct Columns: Equatable {
    static let navigation: CGFloat = 184
    static let rail: CGFloat = 56
    // Three small covers, two gaps, outside margins and a non-overlay scroller.
    static let browserMinimum: CGFloat = 420
    let navigationWidth: CGFloat
    let showsFilters: Bool
    let showsInspector: Bool
    let maximumInspectorWidth: CGFloat

    @MainActor init(width: CGFloat, compact: Bool, filters: Bool, inspector: Bool,
                    preferredInspector: CGFloat, prefersFilters: Bool) {
      let range = InspectorColumn<EmptyView>.widths
      let filterWidth = FilterSidebar.width + FilterSidebar.inset
      let minimumNav = compact ? 0 : Self.rail
      // Handle the short interval before a live resize settles as well.
      let canFitBoth = width >= minimumNav + Self.browserMinimum + filterWidth + range.lowerBound + 0.5
      let oneOnly = filters && inspector && (compact || !canFitBoth)
      showsFilters = filters && (!oneOnly || prefersFilters)
      showsInspector = inspector && (!oneOnly || !prefersFilters)
      let free = width - Self.browserMinimum - (showsFilters ? filterWidth : 0)
      let details = showsInspector ? min(range.upperBound, max(range.lowerBound, preferredInspector)) + 0.5 : 0
      navigationWidth = compact ? 0 : free >= details + Self.navigation ? Self.navigation : Self.rail
      maximumInspectorWidth = max(range.lowerBound, min(range.upperBound, free - navigationWidth - 0.5))
    }
  }
}

/// A single set of destinations and shortcuts, presented as a sidebar when
/// there is room and in the toolbar in compact windows.
struct WorkspaceNavigation: View {
  let width: CGFloat
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovered: SidebarSelection?

  var body: some View {
    let rail = width < ShellLayout.Columns.navigation
    let selected = controller.shell.selection
    VStack(alignment: .leading, spacing: 5) {
      ForEach(PanelTabs.pages, id: \.self) { page in
        if page == .settings { Spacer(minLength: 12) }
        let name = PanelTabs.name(of: page)
        let current = selected == page
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button {
          if !current { controller.shell.open(page) }
        } label: {
          HStack(spacing: 9) {
            Image(systemName: PanelTabs.symbol(of: page))
              .font(.panel(.headline))
              .frame(width: 21)
              .accessibilityHidden(true)
            if !rail {
              Text(verbatim: name)
                .font(.panel(current ? .sectionHeader : .body))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
              Spacer(minLength: 0)
            }
          }
          .foregroundStyle(current ? theme.accent.accent.color : theme.surface.text.color)
          .padding(.horizontal, rail ? 0 : 9)
          .padding(.vertical, 6)
          .frame(maxWidth: .infinity, minHeight: 36)
          .background(current ? theme.cardFill(reduceTransparency: opaque) :
            hovered == page ? theme.surface.hover.color : Color.clear, in: shape)
          .overlay {
            if current {
              shape.strokeBorder(contrast == .increased ? theme.accent.focus.color : theme.surface.line.color,
                                 lineWidth: contrast == .increased ? 1.5 : 0.5)
            }
          }
          .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(name)
        .onHover { inside in
          if inside { hovered = page } else if hovered == page { hovered = nil }
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("tab-\(PanelTabs.identifier(of: page))")
      }
    }
    .padding(.horizontal, rail ? 7 : 10)
    .padding(.vertical, 14)
    .frame(width: width)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(theme.surfaceFill(reduceTransparency: opaque))
    .overlay(alignment: .trailing) {
      Rectangle().fill(theme.surface.line.color).frame(width: 0.5)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: L("Main navigation")))
    .accessibilityIdentifier("workspace-navigation")
  }
}

/// The narrow toolbar retains the keyboard-accessible page tabs. With the
/// sidebar visible, its central item identifies the view or collection in use.
struct WorkspaceTitle: View {
  let title: PanelTitle
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    if controller.shell.isCompact {
      PanelTabs()
    } else {
      VStack(spacing: 0) {
        Text(verbatim: title.title)
          .font(.panel(.sectionHeader))
          .foregroundStyle(theme.surface.text.color)
        if let subtitle = title.subtitle {
          Text(verbatim: subtitle)
            .font(.panel(.caption))
            .foregroundStyle(theme.surface.muted.color)
        }
      }
      .lineLimit(1)
      .frame(maxWidth: 246)
      .help([title.title, title.subtitle].compactMap { $0 }.joined(separator: " · "))
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("workspace-title")
    }
  }
}
