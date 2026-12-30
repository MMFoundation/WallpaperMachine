import SwiftUI

/// Membership, sizes and selection share one sheet. The review never loads
/// artwork for hidden entries or fetches thumbnails for an entire Steam account.
struct WorkshopReviewSheet: View {
  @Bindable var review: WorkshopReviewModel
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.locale) private var locale

  var body: some View {
    let estimate = WorkshopBatch.Estimate(review.selected)
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: review.title)
          .font(.panel(.title))
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 10)
        if !review.isStale, let name = review.sourceName {
          Text(verbatim: name)
            .font(.panel(.callout))
            .foregroundStyle(theme.surface.muted.color)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(name)
        }
      }
      if let receipt = review.receipt {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: L("\(receipt.added) added to downloads"))
            .font(.panel(.sectionHeader))
          if receipt.skipped > 0 {
            Text(verbatim: L("\(receipt.skipped) skipped. Already installed or queued during review."))
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workshop-review-receipt")
      } else if review.isStale {
        Text("Your filters, list or Steam account changed. Refresh before queueing.")
      } else if let failure = review.failure {
        Text(verbatim: failure)
          .foregroundStyle(theme.surface.danger.color)
          .textSelection(.enabled)
      } else if let batch = review.batch {
        choices(batch, estimate: estimate)
          .disabled(review.isSubmitting)
      } else {
        HStack(spacing: 10) {
          LoadingRing()
          Text("Checking missing wallpapers across all pages…")
        }
        .padding(.vertical, 14)
      }
      footer(estimate)
    }
    .font(.panel(.body))
    .foregroundStyle(theme.surface.text.color)
    .padding(20)
    .frame(width: 520, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workshop-download-review")
  }

  @ViewBuilder
  private func choices(_ batch: WorkshopBatch, estimate: WorkshopBatch.Estimate) -> some View {
    Text(verbatim: L("\(batch.total) total · \(batch.installed) installed · \(batch.queued) already in downloads"))
      .font(.panel(.callout))
      .foregroundStyle(theme.surface.muted.color)
    Picker("Download scope", selection: $review.scope) {
      Text(verbatim: L("Match current filters (\(batch.matching.count))"))
        .tag(WorkshopBatch.Scope.matching)
      Text(verbatim: L("All within my age filters (\(batch.withinAgeFilters.count))"))
        .tag(WorkshopBatch.Scope.withinAgeFilters)
    }
    .pickerStyle(.radioGroup)
    .labelsHidden()
    .accessibilityIdentifier("workshop-review-scope")

    PanelCard {
      facts("Hidden by age filters", "\(batch.hiddenByAge)")
      if batch.unavailable > 0 { facts("Unavailable or unsupported", "\(batch.unavailable)") }
      let size = ByteSize.format(estimate.bytes, locale: locale)
      facts("Listed download size", estimate.unknown > 0 ? L("\(size) + \(estimate.unknown) unknown") : size)
      let free = controller.downloads.availableDiskSpaceBytes
      facts("Available space", free.map { ByteSize.format(Double($0), locale: locale) } ?? L("Unavailable"),
            warning: free.map { estimate.bytes > Double($0) } ?? false)
    }
    if !review.visible.isEmpty {
      HStack {
        Text(verbatim: L("\(estimate.count) selected"))
          .font(.panel(.label))
          .accessibilityIdentifier("workshop-review-count")
        Spacer(minLength: 8)
        Button("Select all") { review.selectVisible(true) }
          .disabled(estimate.count == review.visible.count)
        Button("Clear selection") { review.selectVisible(false) }
          .disabled(estimate.count == 0)
      }
      .font(.panel(.callout))
      .buttonStyle(.panelLink)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(review.visible) { item in
            Toggle(isOn: Binding(
              get: { review.includes(item.id) },
              set: { review.include(item.id, $0) })
            ) {
              HStack {
                Text(verbatim: item.title).lineLimit(1).help(item.title)
                Spacer(minLength: 8)
                let rating = WorkshopFilterCatalog.ageLabel(for: item.tags)
                Text(verbatim: rating)
                  .font(.panel(.caption))
                  .foregroundStyle(theme.surface.muted.color)
                  .lineLimit(1)
                  .help(rating)
                  .layoutPriority(1)
                Text(verbatim: item.size > 0 ? ByteSize.text(Double(item.size), locale: locale) : L("Unknown"))
                  .font(.panel(.caption).monospacedDigit())
                  .foregroundStyle(theme.surface.muted.color)
                  .fixedSize()
              }
            }
            .toggleStyle(.checkbox)
            .padding(.vertical, 5)
            .accessibilityIdentifier("workshop-review-item-\(item.id)")
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
      }
      .frame(height: min(104, CGFloat(review.visible.count) * 30 + 8))
      .panelCardSurface()
    } else {
      Text("No missing wallpapers match this choice.")
    }
    Text("Both options keep your age filters. Extra files and unpacking may require more space.")
      .font(.panel(.footnote))
      .foregroundStyle(theme.surface.muted.color)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func facts(_ label: LocalizedStringKey, _ value: String, warning: Bool = false) -> some View {
    HStack {
      Text(label)
      Spacer(minLength: 8)
      if warning {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(theme.surface.danger.color)
          .accessibilityLabel(Text("Warning"))
      }
      Text(verbatim: value)
        .monospacedDigit()
        .foregroundStyle(warning ? theme.surface.danger.color : theme.surface.text.color)
    }
    .font(.panel(.callout))
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .accessibilityElement(children: .combine)
  }

  private func footer(_ estimate: WorkshopBatch.Estimate) -> some View {
    HStack(spacing: 10) {
      if review.isSubmitting { LoadingRing() }
      Spacer(minLength: 8)
      if review.receipt != nil {
        Button("Done", role: .cancel) { controller.downloads.closeWorkshopReview() }
          .buttonStyle(.panelSecondary(size: .small))
          .keyboardShortcut(.cancelAction)
        if controller.workshop.hasDownloadActivity {
          Button("Show in downloads") {
            controller.downloads.closeWorkshopReview()
            controller.downloads.showDownloads()
          }
          .buttonStyle(.panelPrimary(size: .small))
        }
      } else {
        Button("Cancel", role: .cancel) { controller.downloads.closeWorkshopReview() }
          .buttonStyle(.panelSecondary(size: .small))
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("workshop-review-cancel")
        if review.isStale || review.failure != nil {
          Button("Refresh review") {
            controller.launch("workshopRefreshReview") { await review.refresh() }
          }
          .buttonStyle(.panelPrimary(size: .small))
          .disabled(!review.canRefresh)
        } else if review.batch != nil {
          Button(L("Queue \(estimate.count)")) {
            controller.launch("workshopConfirmReview") { await review.submit() }
          }
          .buttonStyle(.panelPrimary(size: .small))
          .disabled(estimate.count == 0 || review.isSubmitting)
          .accessibilityIdentifier("workshop-review-queue")
        }
      }
    }
  }
}
