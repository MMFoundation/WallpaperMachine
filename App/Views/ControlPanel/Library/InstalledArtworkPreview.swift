import SwiftUI

/// The selected wallpaper's preview file, fitted to the available space. The renderer belongs to the explicit
/// Live Preview action, never to the filmstrip's pointer or keyboard focus.
struct InstalledArtworkPreview: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  var body: some View {
    let row = controller.selectedWallpaperID.flatMap { controller.libraryRow(id: $0) }
    VStack(spacing: 8) {
      PreviewCanvas(row: row)
      if let row { PreviewCaption(row: row) }
    }
    .foregroundStyle(theme.surface.text.color)
    .padding(.horizontal, 20)
    .padding(.top, 4)
  }
}

private struct PreviewCanvas: View {
  let row: LibraryRow?
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.panelIsVisible) private var isVisible
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var loaded: (source: PanelImageSource, image: DecodedPanelImage)?
  @State private var failed: PanelImageSource?

  var body: some View {
    let request = isVisible ? row.flatMap { source(for: $0) } : nil
    Color.clear
      .overlay {
        if let loaded, loaded.source == request {
          artwork(loaded.image)
        } else if let cover = row?.coverSource, failed != request {
          PanelImage(source: cover, pointSize: 256, contentMode: .fit)
        } else if failed == request {
          VStack(spacing: 6) {
            Image(systemName: "photo")
              .font(.panel(.pageTitle))
            Text(verbatim: row == nil ? L("Select a wallpaper") : L("No preview image"))
              .font(.panel(.callout))
          }
          .foregroundStyle(theme.surface.muted.color)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: row?.title ?? L("Select a wallpaper")))
      .accessibilityIdentifier("library-preview-artwork")
      .task(id: request) { await load(request) }
  }

  private func artwork(_ image: DecodedPanelImage) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return Image(decorative: image.cgImage, scale: 1)
      .resizable()
      .aspectRatio(contentMode: .fit)
      .overlay {
        if !reduceMotion, let animation = row?.animationSource {
          PreviewAnimation(source: animation).id(animation).allowsHitTesting(false)
        }
      }
      .clipShape(shape)
      .overlay { shape.strokeBorder(theme.surface.line.color, lineWidth: 0.5) }
  }

  private func load(_ request: PanelImageSource?) async {
    loaded = nil
    failed = nil
    guard let request else { return }
    do {
      try await controller.library.sleep(LivePreviewTarget.dwell)
      try Task.checkCancellation()
      let image = try await controller.images.image(for: request, maxPixelSize: WallpaperStillStore.longSide)
      guard !Task.isCancelled else { return }
      loaded = (request, image)
    } catch {
      if !Task.isCancelled { failed = request }
    }
  }

  private func source(for row: LibraryRow) -> PanelImageSource? {
    // A captured desktop poster can be cropped and older than a newly imported preview.
    // Only use it when the project itself has no artwork.
    if let source = row.previewSource { return source }
    guard let still = controller.stillRendering?.existingStill(for: row.id) else { return nil }
    return .wallpaperStill(file: still.file, stamp: still.stamp)
  }
}

/// Mounted only after the selection has settled and its still has loaded. A new source
/// gets fresh state, so no frame from the previous selection can cover the new still.
private struct PreviewAnimation: View {
  let source: PanelImageSource
  @Environment(PanelController.self) private var controller
  @State private var data: Data?

  var body: some View {
    Color.clear
      .overlay {
        if let data { AnimatedPreview(data: data, isPlaying: true, contentMode: .fit) }
      }
      .task {
        let bytes = try? await controller.images.animation(for: source)
        guard !Task.isCancelled else { return }
        data = bytes
      }
  }
}

private struct PreviewCaption: View {
  let row: LibraryRow
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme

  var body: some View {
    HStack(spacing: 10) {
      Text(verbatim: row.title)
        .font(.panel(.sectionHeader))
        .lineLimit(1)
        .help(Text(verbatim: row.title))
      if let rating = controller.wallpaperMetadata(for: row.id).rating {
        Label { Text(verbatim: "\(rating)") } icon: { Image(systemName: "star.fill") }
          .font(.panel(.calloutStrong))
          .foregroundStyle(theme.accent.accent.color)
          .accessibilityLabel(Text(verbatim: rating == 1 ? L("1 star") : L("\(rating) stars")))
      }
      Spacer(minLength: 0)
      if row.isSupported && InspectorPolicy.offersPreview(kind: row.kind, previewAvailable: controller.previewAvailable) {
        let key = PanelActionCoordinator.key("previewWallpaper", id: row.id)
        Button {
          controller.launch(key) { try await controller.previewWithTypedText(row.id) }
        } label: {
          Label("Live Preview", systemImage: "eye")
        }
        .buttonStyle(.panelSecondary(size: .compact))
        .disabled(controller.isBusy(key) || !controller.displayPlayback(for: controller.targetDisplayID).isSelectable)
        .fixedSize()
        .help(L("Open a live preview without changing your desktop"))
        .accessibilityIdentifier("library-live-preview")
      }
    }
  }
}
