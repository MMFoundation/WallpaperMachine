import Darwin
import Foundation
import Observation

/// Library IDs are also local folder names. An ID made only of digits may be private.
/// A project can identify itself with a matching Workshop manifest field. A download
/// that lacks one carries a receipt on the directory the downloader actually installed.
enum WorkshopOrigin {
    private static let attribute = "app.wallpapermachine.workshop-origin"

    private struct Receipt: Codable {
        let itemID: String
        let directory: LinkedFolderDestinationIdentity
        let manifest: ManifestVersion
    }

    /// A local replacement can also be copied into an existing directory. Check
    /// the regular manifest's identity and change time before trusting the receipt.
    private struct ManifestVersion: Codable, Equatable, Sendable {
        let inode: UInt64
        let changed: Int
        let nanoseconds: Int
        let size: Int64

        static func read(_ directory: URL) -> Self? {
            let manifest = directory.appendingPathComponent("project.json")
            var info = stat()
            guard lstat(manifest.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size <= 16 * 1024 * 1024,
                  info.st_flags & UInt32(SF_DATALESS) == 0, access(manifest.path, R_OK) == 0 else { return nil }
            return Self(inode: UInt64(info.st_ino), changed: info.st_ctimespec.tv_sec,
                        nanoseconds: info.st_ctimespec.tv_nsec, size: info.st_size)
        }
    }

    /// Keep a destructive action tied to the copy the user saw before confirmation.
    /// Check both the directory and in-place manifest edits across each suspension.
    struct Installation: Equatable, Sendable {
        private let directory: LinkedFolderDirectoryVersion
        private let manifest: ManifestVersion

        init?(_ id: String, in library: URL) {
            guard SetupPackService.validatedWorkshopID(id) != nil else { return nil }
            let folder = library.appendingPathComponent(id, isDirectory: true)
            guard let directory = LinkedFolderDirectoryVersion.read(folder),
                  let manifest = ManifestVersion.read(folder),
                  WorkshopOrigin.matches(id, in: library),
                  LinkedFolderDirectoryVersion.read(folder) == directory,
                  ManifestVersion.read(folder) == manifest else { return nil }
            self.directory = directory
            self.manifest = manifest
        }
    }

    /// Call only for verified downloads, on the staged directory before the final rename.
    /// A missing volume identity or unavailable extended attributes leave the project usable
    /// locally. A copied attribute cannot identify a different directory as a download.
    static func markDownload(_ itemID: String, in directory: URL) throws {
        guard SetupPackService.validatedWorkshopID(itemID) != nil,
              let identity = LinkedFolderDestinationIdentity.read(directory),
              let manifest = ManifestVersion.read(directory) else { return }
        try write(Receipt(itemID: itemID, directory: identity, manifest: manifest), in: directory)
    }

    private static func write(_ receipt: Receipt, in directory: URL) throws {
        let data = try JSONEncoder().encode(receipt)
        _ = data.withUnsafeBytes {
            setxattr(directory.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
    }

    private static func readReceipt(in directory: URL) -> Receipt? {
        let length = getxattr(directory.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard length > 0, length <= 1024 else { return nil }
        var data = Data(count: length)
        let count = data.withUnsafeMutableBytes {
            getxattr(directory.path, attribute, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
        }
        guard count == length else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }

    /// A storage move can cross volumes. Rebind only a receipt that was valid at
    /// the source, for the exact directory pair created by that move. The bytes of
    /// the manifest must match even if a staged file has the same size and date.
    static func preserveOnMove(
        _ id: String, from source: URL, to target: URL, copy: LinkedFolderStore.CopiedDirectory
    ) {
        guard SetupPackService.validatedWorkshopID(id) != nil else { return }
        let old = source.appendingPathComponent(id, isDirectory: true)
        let new = target.appendingPathComponent(id, isDirectory: true)
        guard let receipt = readReceipt(in: old), receipt.itemID == id, receipt.directory == copy.source,
              LinkedFolderDestinationIdentity.read(old) == copy.source,
              LinkedFolderDestinationIdentity.read(new) == copy.destination,
              ManifestVersion.read(old) == receipt.manifest, let replacement = ManifestVersion.read(new),
              replacement.size == receipt.manifest.size,
              FileManager.default.contentsEqual(atPath: old.appendingPathComponent("project.json").path,
                                                 andPath: new.appendingPathComponent("project.json").path),
              ManifestVersion.read(old) == receipt.manifest, ManifestVersion.read(new) == replacement
        else { return }
        try? write(Receipt(itemID: id, directory: copy.destination, manifest: replacement), in: new)
    }

    /// File checks belong to the background library scan, never the tile or telemetry path.
    static func matches(_ id: String, in library: URL) -> Bool {
        guard SetupPackService.validatedWorkshopID(id) != nil else { return false }
        let directory = library.appendingPathComponent(id, isDirectory: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let version = ManifestVersion.read(directory) else { return false }
        if let receipt = readReceipt(in: directory), receipt.itemID == id,
           receipt.manifest == version, receipt.directory == LinkedFolderDestinationIdentity.read(directory) {
            return ManifestVersion.read(directory) == version
        }
        guard let manifest = WallpaperImportService.readManifest(at: directory),
              WallpaperImportService.inferredWorkshopID(in: manifest) == id else { return false }
        // A scan may overlap a directory swap or an in-place manifest edit.
        var current = stat()
        return lstat(directory.path, &current) == 0 && current.st_mode & S_IFMT == S_IFDIR
            && current.st_dev == info.st_dev && current.st_ino == info.st_ino
            && ManifestVersion.read(directory) == version
    }
}

/// One verdict per library refresh. An old answer must not authorize a replacement
/// that has taken a previous Workshop item's ID while another scan was running.
@MainActor
@Observable
final class WorkshopOriginIndex {
    private(set) var ids = Set<String>()
    private(set) var revision: UInt64 = 0
    private(set) var isRefreshing = false
    @ObservationIgnored private var scan: Task<Set<String>, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    func contains(_ id: String) -> Bool { ids.contains(id) }

    func refresh(library: URL, ids candidates: [String]) async {
        generation &+= 1
        let request = generation
        scan?.cancel()
        isRefreshing = true
        publish([])
        let task = Task.detached(priority: .utility) {
            var result = Set<String>()
            for id in candidates {
                if Task.isCancelled { break }
                if WorkshopOrigin.matches(id, in: library) { result.insert(id) }
            }
            return result
        }
        scan = task
        finish(await task.value, for: request)
    }

    /// A manual update check may overlap library refresh. Wait for the newest
    /// scan instead of interpreting the deliberately empty interim set as final.
    func settledIDs() async -> Set<String> {
        while let pending = scan {
            let request = generation
            finish(await pending.value, for: request)
        }
        return ids
    }

    private func finish(_ verified: Set<String>, for request: UInt64) {
        guard generation == request, scan != nil else { return }
        scan = nil
        publish(verified)
        isRefreshing = false
    }

    private func publish(_ verified: Set<String>) {
        guard ids != verified else { return }
        ids = verified
        revision &+= 1
    }

    /// A failed library rescan may follow an already published local replacement.
    /// Do not let a stale in-flight scan reauthorize the previous installation.
    func invalidate() {
        generation &+= 1
        scan?.cancel()
        scan = nil
        publish([])
        isRefreshing = false
    }

    #if DEBUG
    func setVerifiedForTesting(_ items: Set<String>) {
        if isRefreshing { invalidate() }
        publish(Set(items.compactMap(SetupPackService.validatedWorkshopID)))
    }
    #endif
}
