import SwiftUI

extension WorkshopFollows.Entry {
  var systemImage: String { kind == .author ? "person" : "square.stack" }

  @MainActor
  var kindTitle: String { kind == .author ? L("Author") : L("Collection") }

  @MainActor
  var updateTitle: String? {
    guard unread else { return nil }
    guard let count = additions?.count, count > 0 else { return L("Updated") }
    return count == 1 ? L("1 new item") : L("\(count) new items")
  }

  @MainActor
  var panelDescription: String {
    [kindTitle, name, updateTitle].compactMap { $0 }.joined(separator: " · ")
  }
}

extension WorkshopFollows {
  /// Name the source even in a narrow window. Following lists the rest with their own counts.
  var updateSummary: String? {
    guard let first = entries.first(where: \.unread) else { return nil }
    let more = entries.count(where: \.unread) - 1
    return more > 0 ? first.panelDescription + " · " + L("and \(more) more") : first.panelDescription
  }
}

/// Visible even when a narrow Workshop header collapses the tabs into a menu.
struct WorkshopFollowNotice: View {
  @Environment(PanelController.self) private var controller

  var body: some View {
    let summary = controller.workshop.follows.updateSummary
    if let summary {
      Button {
        controller.workshopBrowser.open(.following)
      } label: {
        Label {
          Text(verbatim: summary).lineLimit(1).truncationMode(.middle)
        } icon: {
          Image(systemName: "bell.badge.fill")
        }
      }
      .buttonStyle(.panelLink)
      .help(Text(verbatim: summary))
      .accessibilityHint(Text("Followed authors and collections"))
      .accessibilityIdentifier("workshop-follow-updates")
    }
  }
}

struct WorkshopFollowRefresh: View {
  let iconsOnly: Bool
  @Environment(PanelController.self) private var controller

  var body: some View {
    let follows = controller.workshop.follows
    let checking = !follows.checking.isEmpty
    let title = checking ? L("Checking…") : L("Check for updates")
    Button {
      follows.refresh(ifDue: false)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "arrow.clockwise").frame(width: 20, height: 20)
        if !iconsOnly { Text(verbatim: title) }
      }
    }
    .buttonStyle(.panelCapsule)
    .disabled(checking || follows.entries.isEmpty)
    .help(title)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityIdentifier("workshop-follow-refresh")
  }
}

struct WorkshopFollowingList: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let follows = controller.workshop.follows
    if follows.entries.isEmpty {
      PanelEmptyState(
        verbatim: L("Followed authors and collections"), systemImage: "star",
        description: L("Open an author or collection and click the star to follow updates here.")
      ) {
        Button("Browse Workshop") { controller.workshopBrowser.open(.browse) }
          .buttonStyle(.panelPrimary)
      }
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          Text("Followed authors and collections")
            .font(.panel(.headline))
            .foregroundStyle(theme.surface.text.color)
            .padding(.vertical, 8)
            .accessibilityAddTraits(.isHeader)
          ForEach(follows.updatesFirst) { entry in
            WorkshopFollowingRow(entry: entry)
          }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
      }
      .accessibilityIdentifier("workshop-follow-list")
    }
  }
}

private struct WorkshopFollowingRow: View {
  let entry: WorkshopFollows.Entry
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    let follows = controller.workshop.follows
    let unfollow = L("Unfollow")
    HStack(spacing: 12) {
      Button {
        controller.workshopBrowser.openFollowed(entry)
      } label: {
        HStack(spacing: 12) {
          Image(systemName: entry.systemImage)
            .font(.panel(.headline))
            .frame(width: 26)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.name)
              .font(.panel(entry.unread ? .sectionHeader : .body))
              .lineLimit(1)
            HStack(spacing: 8) {
              Text(verbatim: entry.kindTitle)
              if let title = entry.updateTitle {
                Label {
                  Text(verbatim: title)
                } icon: {
                  Image(systemName: "bell.badge.fill")
                }
                .foregroundStyle(theme.accent.accent.color)
                .font(.panel(.badge))
              }
              if follows.checking.contains(entry.id) {
                Text("Checking…")
              } else if follows.failed.contains(entry.id) {
                Text("Couldn’t check for updates")
                  .foregroundStyle(theme.surface.danger.color)
              }
            }
            .font(.panel(.callout))
            .foregroundStyle(theme.surface.muted.color)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.forward")
            .foregroundStyle(theme.surface.muted.color)
            .accessibilityHidden(true)
        }
        .foregroundStyle(theme.surface.text.color)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(Text(verbatim: entry.panelDescription))
      .accessibilityIdentifier("workshop-follow-open-\(entry.id)")
      Button {
        follows.toggle(entry.source, name: entry.name)
      } label: {
        Image(systemName: "star.fill").frame(width: 22, height: 22)
      }
      .buttonStyle(.panelCapsule)
      .help(unfollow)
      .accessibilityLabel(Text(verbatim: L("\(unfollow): \(entry.name)")))
      .accessibilityIdentifier("workshop-unfollow-\(entry.id)")
    }
    .padding(.vertical, 10)
    .overlay(alignment: .bottom) { Divider() }
    .accessibilityElement(children: .contain)
  }
}
