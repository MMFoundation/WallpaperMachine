import Foundation

/// Moving wallpapers to the Trash and forgetting everything the app kept about them.
extension PanelController {
  func trashLibraryWallpaper(at folder: URL) throws {
    try recycleWallpaperFolder(folder)
    workshop.removeDownloadRequest(id: folder.lastPathComponent)
  }

  /// The mode belongs to the confirmation, even if the preference changes while the
  /// dialog or the command waits. Automated cleanup always calls trashLibraryWallpaper.
  private func confirmLibraryRemoval(name: String, count: Int, permanently: Bool, hidden: Int) async -> Bool {
    let warning = hidden == 0 ? "" : InstalledBrowserModel.selectionSummary(count: count, hidden: hidden) + "\n\n"
    if permanently {
      return await dialogs.confirm(
        count == 1 ? L("Permanently delete \(name)?") : L("Permanently delete \(count) wallpapers?"),
        detail: warning + L("This cannot be undone. Only the library copies are deleted. Your original files are kept."),
        button: L("Delete Permanently"))
    }
    return await dialogs.confirm(
      count == 1 ? L("Move \(name) to Trash?") : L("Move \(count) wallpapers to Trash?"),
      detail: warning + L("Affected displays switch to another available wallpaper when possible. The original files you imported are not affected."),
      button: L("Move to Trash"))
  }

  func delete(_ id: String) async throws {
    try await removeFromLibrary([id], single: true)
  }

  func deleteWorkshopItem(_ id: String) async throws {
    let copy = try await verifyWorkshopInstallation(id)
    try await removeFromLibrary([id], single: true, workshopCopy: copy)
  }

  func deleteMany(_ ids: [String]) async throws {
    try await removeFromLibrary(ids, single: false)
  }

  private func removeFromLibrary(
    _ requested: [String], single: Bool,
    workshopCopy: WorkshopOrigin.Installation? = nil
  ) async throws {
    try await run(.direct) {
      let ids = try single ? [installedWallpaperID(requested[0])] : installedWallpaperIDs(requested)
      let name = store.librarySnapshot.wallpapers.first { $0.id == ids[0] }?.title ?? ids[0]
      let permanently = permanentlyDeletesWallpapers
      let library = ClientPaths.libraryURL
      let reviewed = await Task.detached(priority: .utility) {
        var folders: [String: LinkedFolderDirectoryVersion] = [:]
        for id in ids {
          guard let folder = try? WallpaperDeletionService.wallpaperURL(id: id, library: library) else { continue }
          folders[id] = LinkedFolderDirectoryVersion.read(folder)
        }
        return folders
      }.value
      // The requested IDs stay fixed. Filters and even the result order can change while
      // reading the folders, so disclose what is hidden when the sheet actually opens.
      let hidden = single ? 0 : self.library.hiddenCount(among: ids)
      guard await confirmLibraryRemoval(name: name, count: ids.count, permanently: permanently, hidden: hidden) else { return }
      try await store.commands.run(choosing: deletionDisplaySlots) {
        if let workshopCopy { try await verifyWorkshopInstallation(ids[0], matching: workshopCopy) }
        let recheck: @MainActor (URL, Set<String>) async throws -> Void = { [self] folder, _ in
          if let workshopCopy { try await verifyWorkshopInstallation(folder.lastPathComponent, matching: workshopCopy) }
          guard !Task.isCancelled, ClientPaths.libraryURL == library, let original = reviewed[folder.lastPathComponent],
            LinkedFolderDirectoryVersion.read(folder) == original
          else { throw WallpaperActionError(message: L("This wallpaper is no longer installed. Refresh your library.")) }
        }
        let report = try await store.deleteWallpapersAsync(ids: ids, afterEjection: recheck) { folder in
          if permanently {
            try FileManager.default.removeItem(at: folder)
            workshop.removeDownloadRequest(id: folder.lastPathComponent)
          } else {
            try trashLibraryWallpaper(at: folder)
          }
        }
        let absent = report.idsStillAbsent(in: ClientPaths.libraryURL)
        let retired = report.deleted.filter(absent.contains)
        if !retired.isEmpty { try await forgetLibraryMetadata(retired) }
        if let first = report.failures.first {
          if single { throw deletionError(first.error, playback: report.playbackError) }
          let titles = Dictionary(
            store.librarySnapshot.wallpapers.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first })
          let details = report.failures.map {
            "\(titles[$0.id] ?? $0.id): \($0.error.localizedDescription)"
          }.joined(separator: "; ")
          let message = permanently
            ? L("Deleted \(report.deleted.count) of \(ids.count) wallpapers. Couldn’t delete \(details)")
            : L("Moved \(report.deleted.count) of \(ids.count) wallpapers to Trash. Couldn’t move \(details)")
          throw deletionError(WallpaperActionError(message: message), playback: report.playbackError)
        }
        if let error = report.playbackError { throw error }
      }
    }
  }

  /// The same removal as `deleteMany`, without asking, for wallpapers whose files left a linked
  /// folder with Mirror deletions on (`LinkedFolderCoordinator`); a large share was already
  /// confirmed in Settings. `stillDue` is asked in the command queue's turn, just before
  /// anything moves, and only ids it still names are removed. Ids no longer installed count as
  /// removed. Answers the removed ids; one that could not be moved stays due.
  func removeLinkedFolderWallpapers(
    _ ids: [String], removal: LinkedFolderRemoval,
    stillDue: @escaping @MainActor () -> Set<String>
  ) async -> LinkedFolderRemovalResult {
    var result = LinkedFolderRemovalResult()
    await store.commands.run(choosing: deletionDisplaySlots) {
      let current = stillDue()
      let installed = Set(store.librarySnapshot.wallpapers.map(\.id))
      let wanted = ids.filter(current.contains)
      let library = ClientPaths.libraryURL
      let checked = await LinkedFolderRemovalPreflight().check(
        Array(wanted.lazy.filter(installed.contains).prefix(Self.batchLimit)), removal: removal, library: library)
      let authorized = stillDue()
      result.retired = (wanted.filter { !installed.contains($0) } + checked.retired).filter(authorized.contains)
      let due = checked.due.filter(authorized.contains)
      guard !due.isEmpty else { return }
      var moved: [String] = []
      var sceneStorage: [String]
      do {
        // Use the reviewed removal path so a reinstall during the bridge rescan
        // keeps the new copy's history and drafts as well as its settings.
        let report = try await store.deleteWallpapersAsync(ids: due, afterEjection: { _, _ in
          guard !Task.isCancelled, ClientPaths.libraryURL == library else { throw CancellationError() }
        }) { url in
          let id = url.lastPathComponent
          guard stillDue().contains(id), let expected = removal.destinations[id],
                LinkedFolderDestinationIdentity.read(url) == expected,
                removal.sourceStillAllowsTrash(id) else { throw CancellationError() }
          try trashLibraryWallpaper(at: url)
          moved.append(id)
        }
        let deleted = Set(report.deleted)
        sceneStorage = moved.filter { !deleted.contains($0) }
        result.failure = report.playbackError?.localizedDescription
        for failure in report.failures where !(failure.error is CancellationError) {
          result.failure = result.failure ?? failure.error.localizedDescription
          AppLog.warn("linked folders: could not finish removing \(failure.id): \(failure.error.localizedDescription)")
        }
      } catch {
        sceneStorage = moved
        result.failure = error.localizedDescription
      }
      result.retired += moved
      guard !moved.isEmpty else { return }
      let cleanupFailure = await finishLinkedCleanup(moved, sceneStorage: sceneStorage)
      result.failure = result.failure ?? cleanupFailure?.localizedDescription
    }
    return result
  }

  /// Deletion can affect every independent display. Automatic choices give way while its
  /// ejections and replacements run; a later user choice still runs after the deletion.
  private var deletionDisplaySlots: [String] {
    store.settingsSnapshot.displays.filter(\.isIndependent).map {
      BridgeStore.activationSlot(displayId: $0.displayId)
    }
  }

  private func deletionError(_ deletion: Error, playback: Error?) -> Error {
    guard let playback else { return deletion }
    return WallpaperActionError(message: "\(deletion.localizedDescription)\n\n\(playback.localizedDescription)")
  }

  private enum Cleanup: String, CaseIterable {
    case favorites, playlistsAndHistory, automations, collections, placements, trim, presets
  }

  func forgetLibraryMetadata(_ ids: [String]) async throws {
    let (_, firstError) = await clean(Dictionary(uniqueKeysWithValues: Cleanup.allCases.map { ($0, ids) }))
    if let firstError { throw firstError }
  }

  private func clean(_ work: [Cleanup: [String]]) async -> (failed: [Cleanup: [String]], firstError: Error?) {
    var failed: [Cleanup: [String]] = [:]
    var firstError: Error?
    for step in Cleanup.allCases {
      guard let ids = work[step], !ids.isEmpty else { continue }
      do {
        switch step {
        case .favorites: try forgetFavorites(ids)
        case .playlistsAndHistory:
          playlists.forget(ids)
          store.history.forget(Set(ids))
          store.usage.forget(Set(ids))
          workshop.updates.forget(ids)
          metadata.forget(ids)
          userShortcuts.removeAll(for: Set(ids))
        case .automations: try automations.forgetWallpapers(Set(ids))
        case .collections: try collections.forget(ids)
        case .placements: try imagePlacement.forget(Set(ids))
        case .trim: try videoTrim.forget(Set(ids))
        case .presets: try await presets.forget(wallpaperIDs: ids)
        }
      } catch {
        failed[step] = ids
        firstError = firstError ?? error
      }
    }
    return (failed, firstError)
  }

  private static let pendingCleanupKey = "WallpaperMachine.linkedFolderRemovalCleanup"
  private static let sceneStorageStep = "sceneStorage"

  func retryLinkedFolderCleanup(using preflight: LinkedFolderRemovalPreflight = LinkedFolderRemovalPreflight()) async {
    guard defaults.object(forKey: Self.pendingCleanupKey) != nil else { return }
    await store.commands.run {
      if let error = await finishLinkedCleanup(using: preflight) {
        AppLog.warn("linked folders: could not finish metadata cleanup: \(error.localizedDescription)")
      }
    }
  }

  private func finishLinkedCleanup(
    _ moved: [String] = [], sceneStorage: [String] = [],
    using preflight: LinkedFolderRemovalPreflight = LinkedFolderRemovalPreflight()
  ) async -> Error? {
    var pending = defaults.dictionary(forKey: Self.pendingCleanupKey) as? [String: [String]] ?? [:]
    let newIDs = Set(moved)
    if !moved.isEmpty {
      for key in Cleanup.allCases.map(\.rawValue) + [Self.sceneStorageStep] {
        let previous = (pending[key] ?? []).filter { !newIDs.contains($0) }
        let combined = previous + (key == Self.sceneStorageStep ? sceneStorage : moved)
        pending[key] = combined.isEmpty ? nil : combined
      }
      defaults.set(pending, forKey: Self.pendingCleanupKey)
    }
    guard !pending.isEmpty else { return nil }
    let attempted = moved.isEmpty ? Set(pending.values.joined()) : newIDs
    let storageIDs = pending[Self.sceneStorageStep] ?? []
    let library = ClientPaths.libraryURL
    let candidates = await preflight.prepareCleanup(
      attempted, removingSceneStorage: Set(storageIDs), library: library)
    let settledStorage = candidates.removedSceneStorage.union(candidates.occupied)
    let remainingStorage = storageIDs.filter { !settledStorage.contains($0) }
    pending[Self.sceneStorageStep] = remainingStorage.isEmpty ? nil : remainingStorage
    let absent: Set<String>
    if let version = candidates.version, LinkedFolderDirectoryVersion.read(library) == version {
      absent = candidates.absent
    } else {
      absent = []
    }
    let work = Dictionary(uniqueKeysWithValues: Cleanup.allCases.map { step in
      (step, (pending[step.rawValue] ?? []).filter(absent.contains))
    })
    let (failed, firstError) = await clean(work)
    let settled = absent.union(candidates.occupied)
    for step in Cleanup.allCases {
      let remaining = (pending[step.rawValue] ?? []).filter { !settled.contains($0) } + (failed[step] ?? [])
      pending[step.rawValue] = remaining.isEmpty ? nil : remaining
    }
    if pending.isEmpty { defaults.removeObject(forKey: Self.pendingCleanupKey) }
    else { defaults.set(pending, forKey: Self.pendingCleanupKey) }
    return candidates.firstError ?? firstError
  }
}
