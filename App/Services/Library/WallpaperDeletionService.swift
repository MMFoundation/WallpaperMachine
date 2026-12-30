import Foundation

enum WallpaperDeletionService {
    private static func validateID(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\\"), !id.utf8.contains(0) else {
            throw failure(String(localized: "Invalid wallpaper ID. Nothing was deleted."))
        }
    }

    static func wallpaperURL(id: String, library: URL) throws -> URL {
        try validateID(id)
        let item = library.appendingPathComponent(id, isDirectory: true)
        let notManaged = String(localized: "This wallpaper is not a folder in the managed library. Nothing was deleted.")
        // A symbolic link is never followed: only a real directory directly inside the library qualifies.
        guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              item.resolvingSymlinksInPath().deletingLastPathComponent().path
                == library.resolvingSymlinksInPath().path else {
            throw failure(notManaged)
        }
        return item
    }

    /// Trashes the wallpaper's folder, then deletes its scene scripts' saved `localStorage`
    /// (`<sceneStorage>/<id>`) and the playable copies of its video (`DerivedVideoCache`), which
    /// belong to the wallpaper and go with it.
    static func moveToTrash(id: String, library: URL,
                            sceneStorage: URL = ClientPaths.sceneStorageURL,
                            derivedVideos: DerivedVideoCache = .shared,
                            recycle: (URL) throws -> Void = { url in
                                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                            }) throws {
        let folder = try wallpaperURL(id: id, library: library)
        let libraryBefore = LinkedFolderDirectoryVersion.read(library)
        let storage = sceneStorage.appendingPathComponent(id, isDirectory: true)
        let sceneBefore = LinkedFolderDirectoryVersion.read(storage)
        let storageRoot = LinkedFolderDirectoryVersion.read(sceneStorage)
        try recycle(folder)
        // An import can publish another installation under this ID as soon as
        // the old folder leaves. Its playable copies and scene data belong to it.
        guard let libraryBefore, let current = LinkedFolderDirectoryVersion.read(library),
              current.device == libraryBefore.device, current.inode == libraryBefore.inode,
              LinkedFolderRemoval.originalAllowsTrash(id, in: library) else { return }
        derivedVideos.removeCopies(under: folder)
        guard let storageRoot, let sceneBefore, LinkedFolderDirectoryVersion.read(sceneStorage) == storageRoot,
              LinkedFolderDirectoryVersion.read(storage) == sceneBefore,
              LinkedFolderDirectoryVersion.read(library) == current,
              LinkedFolderRemoval.originalAllowsTrash(id, in: library) else { return }
        try forgetSceneStorage(id: id, sceneStorage: sceneStorage)
    }

    static func forgetSceneStorage(id: String, sceneStorage: URL = ClientPaths.sceneStorageURL) throws {
        try validateID(id)
        if LinkedFolderRemoval.isAbsent(sceneStorage) == true { return }
        // This is also used by pending linked-folder cleanup, independently
        // of moveToTrash's validation of the storage root.
        guard LinkedFolderDirectoryVersion.read(sceneStorage) != nil else { throw CocoaError(.fileReadNoPermission) }
        let storage = sceneStorage.appendingPathComponent(id, isDirectory: true)
        do { try FileManager.default.removeItem(at: storage) }
        catch CocoaError.fileNoSuchFile {}
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "WallpaperMachine.Deletion", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Outcome of a batch deletion; ids keep the order they were requested in.
struct WallpaperDeletionReport {
    var deleted: [String] = []
    var failures: [(id: String, error: Error)] = []
    var playbackFailures: [(display: String, error: Error)] = []

    /// A deletion and a later cleanup are separate decisions. A rescan or a
    /// playback replacement may already have yielded this ID to another project.
    struct ConfirmedAbsence: Sendable {
        let library: URL
        let version: LinkedFolderDirectoryVersion
        let ids: Set<String>

        static func check(_ ids: Set<String>, in library: URL, before: LinkedFolderDirectoryVersion?) async -> Self? {
            guard !ids.isEmpty, let before else { return nil }
            return await Task.detached(priority: .utility) { () -> Self? in
                guard let current = LinkedFolderDirectoryVersion.read(library),
                      current.device == before.device, current.inode == before.inode else { return nil }
                let absent = ids.filter { LinkedFolderRemoval.originalAllowsTrash($0, in: library) }
                guard LinkedFolderDirectoryVersion.read(library) == current else { return nil }
                return Self(library: library, version: current, ids: absent)
            }.value
        }
    }

    var absence: ConfirmedAbsence?

    /// Recheck on the main actor after every suspension before clearing settings.
    func idsStillAbsent(in library: URL) -> Set<String> {
        guard let absence, absence.library == library,
              LinkedFolderDirectoryVersion.read(library) == absence.version else { return [] }
        return absence.ids
    }

    var playbackError: Error? {
        guard !playbackFailures.isEmpty else { return nil }
        let details = playbackFailures.map { "\($0.display): \($0.error.localizedDescription)" }.joined(separator: "; ")
        return NSError(domain: "WallpaperMachine.Deletion", code: 2,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "Playback could not be restored: \(details)")])
    }
}
