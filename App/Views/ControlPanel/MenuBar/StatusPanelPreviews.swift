import Foundation

/// One opening's visible previews. The artwork, switcher and history can show the same file:
/// they share its bytes until the last copy leaves, but draw their own size of frame.
@MainActor
final class StatusPanelPreviews {
  struct Source: Hashable {
    let file: URL
    let stamp: UInt64
    fileprivate var key: String { "\(stamp)|\(file.path)" }
  }

  private let images: PanelImagePipeline
  private let animations = LibraryPreviewAnimations()
  private var readers: [Source: Int] = [:]
  private var tasks: [Source: Task<Void, Never>] = [:]
  private var scheduler = LivePreviewScheduler()

  init(images: PanelImagePipeline) { self.images = images }

  subscript(source: Source) -> Data? { animations[source.key] }

  func attach(_ source: Source) {
    readers[source, default: 0] += 1
    if readers[source] == 1 { schedule() }
  }

  func detach(_ source: Source) {
    guard let count = readers[source] else { return }
    if count > 1 {
      readers[source] = count - 1
      return
    }
    readers[source] = nil
    tasks.removeValue(forKey: source)?.cancel()
    animations[source.key] = nil
    schedule()
  }

  func stop() {
    for task in tasks.values { task.cancel() }
    tasks.removeAll()
    readers.removeAll()
    scheduler.releaseAll()
    animations.removeAll()
  }

  private func schedule() {
    let tiles = readers.keys.map {
      LivePreviewScheduler.Tile(id: $0.key, isOnScreen: true, hasAnimation: true, hasStill: true)
    }
    scheduler.retire(keeping: Set(tiles.map(\.id)))
    scheduler.update(tiles: tiles, stillsSettled: true, isHidden: false)
    for source in readers.keys where scheduler.states[source.key] == .loading && tasks[source] == nil {
      tasks[source] = Task { [weak self, images] in
        guard !Task.isCancelled else { return }
        let data = try? await images.animation(for: .libraryPreview(file: source.file))
        guard !Task.isCancelled, let self else { return }
        self.tasks[source] = nil
        self.animations[source.key] = data
        self.scheduler.finish(source.key, loaded: data != nil)
        self.schedule()
      }
    }
  }
}
