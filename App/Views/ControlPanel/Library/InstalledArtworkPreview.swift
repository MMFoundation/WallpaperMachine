import SwiftUI

/// The selected wallpaper's preview file, fitted to the available space. The renderer belongs to the explicit
/// Live Preview action, never to the filmstrip's pointer or keyboard focus.
struct InstalledArtworkPreview: View {
  @Environment(PanelController.self) private var controller
  @Environment(\.panelTheme) private var theme
  @Environment(\.panelIsVisible) private var isVisible
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var loaded: (source: PanelImageSource, image: DecodedPanelImage)?
  @State private var animation: (source: PanelImageSource, data: Data)?
  @State private var failed: PanelImageSource?

  var body: some View {
    let row = controller.selectedWallpaperID.flatMap { controller.libraryRow(id: $0) }
    let source = row.flatMap { self.source(for: $0) }
    let request = isVisible ? source : nil
    let animationRequest = isVisible && !reduceMotion ? row?.animationSource : nil
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(spacing: 8) {
      Color.clear
        .overlay {
          if let loaded, loaded.source == request {
            Image(decorative: loaded.image.cgImage, scale: 1)
              .resizable()
              .aspectRatio(contentMode: .fit)
              .overlay {
                if let animation, animation.source == animationRequest {
                  AnimatedPreview(data: animation.data, isPlaying: true, contentMode: .fit)
                    .allowsHitTesting(false)
                }
              }
              .clipShape(shape)
              .overlay { shape.strokeBorder(theme.surface.line.color, lineWidth: 0.5) }
          } else if let cover = row?.coverSource, failed != request {
            PanelImage(source: cover, pointSize: 256, contentMode: .fit)
          } else if row == nil || source == nil || failed == request {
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
      if let row {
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
    .foregroundStyle(theme.surface.text.color)
    .padding(.horizontal, 20)
    .padding(.top, 4)
    .task(id: animationRequest) {
      animation = nil
      guard let animationRequest else { return }
      do {
        try await controller.library.sleep(LivePreviewTarget.dwell)
        try Task.checkCancellation()
        let data = try await controller.images.animation(for: animationRequest)
        guard !Task.isCancelled else { return }
        animation = (animationRequest, data)
      } catch {
        // A single frame or an over-budget animation keeps its still.
      }
    }
    .task(id: request) {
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
  }

  private func source(for row: LibraryRow) -> PanelImageSource? {
    // A captured desktop poster can be cropped and older than a newly imported preview.
    // Only use it when the project itself has no artwork.
    if let source = row.previewSource { return source }
    guard let still = controller.stillRendering?.existingStill(for: row.id) else { return nil }
    return .wallpaperStill(file: still.file, stamp: still.stamp)
  }
}
