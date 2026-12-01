import SwiftUI

/// The motion layer over a stamped still. A clipped-off, untargeted or closing cover gives its
/// animation back; leaving and coming back to the same file starts from its current stamp.
struct StatusPanelPreview: View {
  let wallpaper: StatusPanelModel.Wallpaper?
  let isHovering: Bool

  @Environment(StatusPanelController.self) private var controller
  @Environment(\.panelIsVisible) private var isVisible
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isFocused) private var isFocused
  @State private var inViewport = false
  @State private var attached: StatusPanelPreviews.Source?

  var body: some View {
    let source = controller.previewSource(
      for: wallpaper, isVisible: isVisible && inViewport, reduceMotion: reduceMotion,
      isTargeted: isHovering || isFocused)
    Color.clear
      .overlay {
        if let source, source == attached, let data = controller.previews[source] {
          AnimatedPreview(data: data, isPlaying: true)
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .onGeometryChange(for: Bool.self) { geometry in
        let bounds = CGRect(origin: .zero, size: geometry.size)
        return !(geometry.bounds(of: .scrollView).map(bounds.intersection) ?? bounds).isEmpty
      } action: { inViewport = $0 }
      .task(id: source) {
        guard !Task.isCancelled else { return }
        detach()
        guard let source else { return }
        if controller.playsPreviewsOnHover {
          do { try await Task.sleep(for: LivePreviewTarget.dwell) } catch { return }
        }
        guard !Task.isCancelled, controller.isStarted else { return }
        controller.previews.attach(source)
        attached = source
      }
      .onDisappear { detach() }
  }

  private func detach() {
    if let attached { controller.previews.detach(attached) }
    attached = nil
  }
}
