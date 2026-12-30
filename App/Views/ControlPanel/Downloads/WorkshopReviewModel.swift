import Foundation
import Observation

/// A single, cancellable review. Loading and choosing never hold the command queue.
@MainActor
@Observable
final class WorkshopReviewModel: Identifiable {
  struct Receipt: Equatable {
    let added: Int
    let skipped: Int
  }

  /// Snapshot submitted filters, not the last successfully displayed page. A
  /// failed search may leave that page showing a less restrictive old query.
  struct Context: Equatable {
    let browser: WorkshopSource
    let accountID: String?
    let downloadAccount: UInt64?
    let steamCMDAccount: String?
    let signOut: UInt64
    let order: WorkshopFavoritesOrder
    let tags: [String]
    let excluded: [String]

    @MainActor
    init(_ workshop: WorkshopStore) {
      browser = workshop.source
      accountID = workshop.steamWebSession?.steamID
      downloadAccount = workshop.nativeSession?.token?.steamID
      steamCMDAccount = downloadAccount == nil ? WorkshopStore.normalizedAccount(workshop.suggestedAccount) : nil
      signOut = workshop.webSignOutGeneration
      order = workshop.favoritesOrder
      tags = workshop.tags
      excluded = workshop.excludedTags
    }
  }

  let id = UUID()
  unowned let controller: PanelController
  private(set) var source: WorkshopBatchSource
  private var context: Context
  private var subscriptionEditRevision: UInt64 = 0
  private(set) var batch: WorkshopBatch?
  private(set) var receipt: Receipt?
  private(set) var failure: String?
  private(set) var isSubmitting = false
  private(set) var isLoading = false
  var scope: WorkshopBatch.Scope = .matching
  private var excludedIDs = Set<String>()
  @ObservationIgnored private var generation = UUID()
  @ObservationIgnored private var read: Task<Void, Never>?

  init(source: WorkshopBatchSource, controller: PanelController) {
    self.source = source
    self.controller = controller
    context = Context(controller.workshop)
  }

  var filtersPending: Bool {
    controller.isBusy(PanelActionCoordinator.key("workshopSearch"))
  }

  var isStale: Bool {
    filtersPending || context != Context(controller.workshop)
      || (source == .subscriptions && subscriptionEditRevision != controller.workshop.subscriptionEditRevision)
      || (!isLoading && batch == nil && failure == nil)
  }
  var canRefresh: Bool {
    !filtersPending && !isSubmitting
      && (context.browser == controller.workshop.source || WorkshopBatchSource(controller.workshop.source) != nil)
  }

  var title: String {
    switch source {
    case .subscriptions: L("Review subscriptions")
    case .favorites: L("Review favorites")
    case .collection: L("Review collection")
    }
  }

  var sourceName: String? {
    if case .collection(let id) = source {
      return controller.workshop.source.id == id ? controller.workshop.source.name : nil
    }
    return controller.workshop.steamWebSession?.personaName
  }

  var visible: [WorkshopItem] { batch?.items(in: scope) ?? [] }
  var selected: [WorkshopItem] { visible.filter { !excludedIDs.contains($0.id) } }

  func includes(_ id: String) -> Bool { !excludedIDs.contains(id) }

  func include(_ id: String, _ include: Bool) {
    if include { excludedIDs.remove(id) } else { excludedIDs.insert(id) }
  }

  func selectVisible(_ include: Bool) {
    if include { excludedIDs.subtract(visible.map(\.id)) }
    else { excludedIDs.formUnion(visible.map(\.id)) }
  }

  func cancel() {
    generation = UUID()
    read?.cancel()
    read = nil
  }

  func refresh() async {
    guard canRefresh, receipt == nil, controller.downloads.workshopReview === self else { return }
    cancel()
    let token = generation
    let controller = controller
    let workshop = controller.workshop
    if context.browser != workshop.source {
      guard let next = WorkshopBatchSource(workshop.source) else { return }
      source = next
    }
    let context = Context(workshop)
    self.context = context
    subscriptionEditRevision = workshop.subscriptionEditRevision
    let source = source
    isLoading = true
    batch = nil
    failure = nil
    scope = .matching
    excludedIDs = []
    let installed = Set(controller.store.librarySnapshot.wallpapers.map(\.id))
    let reserved = workshop.batchReservedIDs
    controller.downloads.refreshAvailableDiskSpace()
    let task = Task { @MainActor [weak self] in
      defer {
        if self?.generation == token { self?.isLoading = false }
      }
      do {
        let contents = try await workshop.batchContents(
          source, skipping: installed.union(reserved), order: context.order)
        try Task.checkCancellation()
        guard let self, generation == token, !isStale else { return }
        // Items installed or queued during the read stay out even if they were
        // removed again. A second check runs at commit, and a final one on disk.
        let liveInstalled = installed.union(controller.store.librarySnapshot.wallpapers.map(\.id))
        let liveReserved = reserved.union(workshop.batchReservedIDs)
        let result = await Task.detached(priority: .userInitiated) {
          WorkshopBatch(contents: contents, installedIDs: liveInstalled, queuedIDs: liveReserved,
                        tags: context.tags, excludedTags: context.excluded)
        }.value
        guard generation == token, !Task.isCancelled, !isStale else { return }
        batch = result
      } catch {
        guard let self, generation == token, !Task.isCancelled else { return }
        failure = error.localizedDescription
      }
    }
    read = task
    await task.value
    if generation == token { read = nil }
  }

  func submit() async {
    guard !isLoading, !isSubmitting, !isStale, receipt == nil, batch != nil,
          controller.downloads.workshopReview === self else { return }
    let chosen = selected
    guard !chosen.isEmpty else { return }
    isSubmitting = true
    defer { isSubmitting = false }
    let token = generation
    let controller = controller
    do {
      try await controller.store.commands.run {
        guard generation == token, !Task.isCancelled, !isStale,
              !controller.isStopped, controller.downloads.workshopReview === self else { return }
        let added = try controller.workshop.queueReviewedMissing(
          chosen, rememberSession: controller.remembersSession, bridge: controller.store)
        receipt = Receipt(added: added, skipped: chosen.count - added)
      }
    } catch {
      if generation == token { failure = error.localizedDescription }
    }
  }
}
