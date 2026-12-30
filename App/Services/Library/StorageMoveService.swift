import Darwin
import Foundation

/// Moves the wallpaper library and the downloads (`StorageLocation.movedItems`) to another folder,
/// such as one on an external drive, or back into the app-support folder.
///
/// A move has two halves. `prepare` copies everything to the new folder while the app runs, so the
/// long part has a progress bar and can be cancelled; nothing the app uses changes. The next launch
/// (`applyPending`, before any store, preference or renderer opens the library) copies what changed
/// since, puts the copy in place, records the new folder and only then retires the old copy, which
/// is deleted in the background. Until that record is written the old library is untouched and
/// still in use, so a failure at any step leaves the app as it was. On one volume nothing is
/// copied: the launch renames the folders.
struct StorageMoveService: Sendable {
    static let pendingFileName = ".PendingStorageMove.json"
    static let failureFileName = ".StorageMoveFailure.json"
    static let retiredListName = ".RetiredStorage.json"
    /// The copy being prepared, inside the new storage root until the launch publishes it.
    static let stagingName = ".WallpaperMachineMove"
    /// An old copy waiting to be deleted, inside the root it was moved out of.
    static let retiredPrefix = ".WallpaperMachineMoved-"

    /// A prepared move, waiting for the next launch.
    struct Pending: Codable, Equatable, Sendable {
        /// The storage root the library is moved out of.
        var source: String
        /// The chosen folder; nil moves back into the app-support folder.
        var target: StorageLocation?
        /// Whether everything was copied to the target (another volume) or is renamed at launch.
        var copied: Bool
        var bytes: Int64
        var copiedWallpapers: [String: LinkedFolderStore.CopiedDirectory]?
        // Older records predate these checks. New moves must find the same
        // directories even after a volume was unmounted and remounted.
        var sourceDirectory: LinkedFolderDestinationIdentity?
        var targetDirectory: LinkedFolderDestinationIdentity?
        var stagingDirectory: LinkedFolderDestinationIdentity?
        /// Only retire a reconciled directory while its published copy is still there.
        struct Retirement: Codable, Equatable, Sendable {
            let originals: [String: LinkedFolderDestinationIdentity]
            let published: [String: LinkedFolderDestinationIdentity]
        }
        var retirement: Retirement?
    }

    /// What `plan` checked and `prepare` carries out.
    struct Plan: Equatable, Sendable {
        let source: URL
        let targetRoot: URL
        let target: StorageLocation?
        /// What the library and the downloads hold now.
        let bytes: Int64
        let copies: Bool
        let sourceDirectory: LinkedFolderDestinationIdentity
        let targetParent: LinkedFolderDestinationIdentity
        let targetDirectory: LinkedFolderDestinationIdentity?
        let interruptedCopy: LinkedFolderDestinationIdentity?
    }

    struct Report: Equatable, Sendable {
        let target: StorageLocation?
    }

    let support: URL
    private let volumes: any StorageVolumeInspecting

    init(support: URL = ClientPaths.supportURL, volumes: any StorageVolumeInspecting = FileSystemVolumes()) {
        self.support = support
        self.volumes = volumes
    }

    // MARK: State

    var pending: Pending? {
        guard let data = try? Data(contentsOf: support.appendingPathComponent(Self.pendingFileName)) else { return nil }
        return try? JSONDecoder().decode(Pending.self, from: data)
    }

    /// Why the last launch could not finish a move, until another move is prepared or it is dismissed.
    var lastFailure: String? {
        guard let data = try? Data(contentsOf: support.appendingPathComponent(Self.failureFileName)) else { return nil }
        return try? JSONDecoder().decode(String.self, from: data)
    }

    func dismissFailure() {
        try? FileManager.default.removeItem(at: support.appendingPathComponent(Self.failureFileName))
    }

    // MARK: Planning

    /// Checks a move into a `WallpaperMachine` folder inside `parent`, or back into the app-support
    /// folder for nil, without changing anything.
    func plan(moveTo parent: URL?) throws -> Plan {
        let resolution = StorageLocation.resolve(support: support)
        let source: URL
        switch resolution {
        case .support: source = support
        case .chosen(let url): source = url
        case .unavailable: throw StorageMoveError(String(localized: "The current wallpaper library is not available, so it cannot be moved."))
        }
        guard pending == nil else {
            throw StorageMoveError(String(localized: "A move is already waiting for the next launch. Cancel it before choosing another folder."))
        }
        try requireNoInterruptedRestore()
        guard let sourceDirectory = try Self.directory(at: source) else { throw Self.changedFolder }
        try Self.checkContainers(in: source)
        let targetRoot: URL
        let target: StorageLocation?
        if let parent {
            let folder = Self.canonical(parent)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw StorageMoveError(String(localized: "Choose a folder that exists."))
            }
            targetRoot = folder.appendingPathComponent(StorageLocation.folderName, isDirectory: true)
            guard !Self.contains(targetRoot, in: Self.canonical(support)), !Self.contains(targetRoot, in: Self.canonical(source)),
                  !Self.contains(Self.canonical(source), in: targetRoot) else {
                throw StorageMoveError(String(localized: "Choose a folder outside WallpaperMachine’s own folders."))
            }
            if try Self.directory(at: targetRoot) != nil {
                guard Self.isEmptyDirectory(targetRoot, allowing: [StorageLocation.markerName, Self.stagingName]) else {
                    throw StorageMoveError(String(localized: "“\(folder.path)” already has a folder named WallpaperMachine. Choose another folder, or move that one away first."))
                }
            }
            try checkVolume(of: folder)
            target = StorageLocation(path: targetRoot.path, id: UUID().uuidString)
        } else {
            guard case .chosen = resolution else {
                throw StorageMoveError(String(localized: "The wallpaper library is already on this Mac."))
            }
            targetRoot = support
            target = nil
            try Self.checkContainers(in: support)
            for item in StorageLocation.movedItems {
                let existing = support.appendingPathComponent(item)
                guard !FileManager.default.fileExists(atPath: existing.path) || Self.isEmptyDirectory(existing) else {
                    throw StorageMoveError(String(localized: "WallpaperMachine’s folder on this Mac already holds “\(item)”. Move it away, then try again."))
                }
            }
        }
        guard let parentDirectory = try Self.directory(at: targetRoot.deletingLastPathComponent()) else {
            throw Self.changedFolder
        }
        let targetDirectory = try Self.directory(at: targetRoot)
        let interruptedCopy = try Self.interruptedCopy(at: targetRoot, target: target)
        let bytes = StorageCopier.bytes(in: StorageLocation.movedItems.map { source.appendingPathComponent($0) })
        let sourceVolume = try volumes.volume(of: source)
        let targetVolume = try volumes.volume(of: target == nil ? support : targetRoot.deletingLastPathComponent())
        let copies = sourceVolume.identifier != targetVolume.identifier
        // What the copy needs, and room left for the downloads it is moved for.
        if copies, let available = targetVolume.availableBytes, available < bytes + Self.headroom(for: bytes) {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            throw StorageMoveError(String(localized: "Not enough free space: the library and downloads need about \(formatter.string(fromByteCount: bytes + Self.headroom(for: bytes))) and only \(formatter.string(fromByteCount: available)) is available there."))
        }
        return Plan(source: source, targetRoot: targetRoot, target: target, bytes: bytes, copies: copies,
                    sourceDirectory: sourceDirectory, targetParent: parentDirectory, targetDirectory: targetDirectory,
                    interruptedCopy: interruptedCopy)
    }

    /// A drive that holds the library must publish downloads by an exclusive rename and keep the
    /// hard links the files chosen for wallpapers use: APFS and Mac OS Extended do, ExFAT, FAT and
    /// network shares do not.
    private func checkVolume(of folder: URL) throws {
        let volume = try volumes.volume(of: folder)
        guard volume.isLocal else {
            throw StorageMoveError(String(localized: "Choose a folder on a disk connected to this Mac, not a network share."))
        }
        guard !volume.isReadOnly, FileManager.default.isWritableFile(atPath: folder.path) else {
            throw StorageMoveError(String(localized: "WallpaperMachine cannot write to this folder. Choose another one."))
        }
        guard volume.supportsExclusiveRenaming, volume.supportsHardLinks else {
            throw StorageMoveError(String(localized: "This disk’s format cannot hold the wallpaper library. Use a disk formatted as APFS or Mac OS Extended."))
        }
    }

    private static func headroom(for bytes: Int64) -> Int64 { max(512 * 1024 * 1024, bytes / 20) }

    /// A backup restore that stopped part-way is put right at the next launch from a journal that
    /// names where the library was; moving the library first would take it away from there.
    private func requireNoInterruptedRestore() throws {
        let transaction = support.appendingPathComponent(WallpaperBackupService.transactionDirectoryName)
        guard !FileManager.default.fileExists(atPath: transaction.path) else {
            throw StorageMoveError(String(localized: "A backup restore that did not finish is put right the next time you open WallpaperMachine. Move the library after that."))
        }
    }

    // MARK: Preparing

    /// Copies the library and the downloads to the plan's folder when it is on another volume, and
    /// records the move for the next launch. Cancelling removes what it copied. `progress` gets the
    /// bytes copied so far.
    func prepare(_ plan: Plan, progress: @escaping @Sendable (Int64) -> Void = { _ in }) throws {
        guard pending == nil else {
            throw StorageMoveError(String(localized: "A move is already waiting for the next launch. Cancel it before choosing another folder."))
        }
        try Task.checkCancellation()
        try requireNoInterruptedRestore()
        guard try Self.directory(at: plan.source) == plan.sourceDirectory,
              try Self.directory(at: plan.targetRoot.deletingLastPathComponent()) == plan.targetParent,
              try Self.directory(at: plan.targetRoot) == plan.targetDirectory,
              try Self.interruptedCopy(at: plan.targetRoot, target: plan.target) == plan.interruptedCopy
        else { throw Self.changedFolder }
        try Self.checkContainers(in: plan.source)
        dismissFailure()
        let staging = plan.targetRoot.appendingPathComponent(Self.stagingName, isDirectory: true)
        if plan.targetDirectory == nil {
            try FileManager.default.createDirectory(at: plan.targetRoot, withIntermediateDirectories: false)
        }
        guard let directory = try Self.directory(at: plan.targetRoot) else { throw Self.changedFolder }
        if plan.target != nil {
            guard Self.isEmptyDirectory(plan.targetRoot, allowing: [StorageLocation.markerName, Self.stagingName])
            else { throw Self.changedFolder }
        }
        // Only restart an interrupted copy in a marked destination. A matching
        // hidden folder name by itself does not establish ownership.
        if plan.interruptedCopy != nil { try FileManager.default.removeItem(at: staging) }
        var record = Pending(source: plan.source.path, target: plan.target, copied: plan.copies, bytes: plan.bytes,
                             sourceDirectory: plan.sourceDirectory, targetDirectory: directory)
        do {
            if let target = plan.target {
                try StorageLocation.writeMarker(target.id, at: plan.targetRoot)
            }
            if plan.copies {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                guard let created = try Self.directory(at: staging) else { throw Self.changedFolder }
                record.stagingDirectory = created
                // Moving back has no marker in the destination support folder.
                if plan.target == nil { try StorageLocation.writeMarker(UUID().uuidString, at: staging) }
                // A live library can change while it is read: what goes missing meanwhile is left
                // to the launch, which copies the library once more as it is then.
                record.copiedWallpapers = try copyItems(from: plan.source, to: staging, prepared: nil, progress: progress)
            }
            try Task.checkCancellation()
            try writePending(record)
        } catch {
            Self.discardTarget(root: plan.targetRoot, pending: record)
            throw error
        }
    }

    private func writePending(_ record: Pending) throws {
        try JSONEncoder().encode(record).write(to: support.appendingPathComponent(Self.pendingFileName), options: .atomic)
    }

    private func copyItems(from source: URL, to staging: URL, prepared: [String: LinkedFolderStore.CopiedDirectory]?,
                           progress: @escaping (Int64) -> Void = { _ in }) throws -> [String: LinkedFolderStore.CopiedDirectory] {
        let sourceLibrary = source.appendingPathComponent("Library", isDirectory: true)
        let stagedLibrary = staging.appendingPathComponent("Library", isDirectory: true)
        var copies: [String: LinkedFolderStore.CopiedDirectory] = [:]
        if let prepared, LinkedFolderDestinationIdentity.read(staging) != nil, LinkedFolderDestinationIdentity.read(stagedLibrary) != nil {
            for (id, copy) in prepared {
                guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.utf8.contains(0) else { continue }
                let old = sourceLibrary.appendingPathComponent(id)
                let staged = stagedLibrary.appendingPathComponent(id)
                guard let current = LinkedFolderDestinationIdentity.read(old),
                      LinkedFolderDestinationIdentity.read(staged) == copy.destination else { continue }
                if current == copy.source {
                    copies[id] = copy
                } else {
                    try FileManager.default.removeItem(at: staged)
                }
            }
        }
        let copier = StorageCopier(tolerant: prepared == nil, didCreateDirectory: { old, new in
            guard old.deletingLastPathComponent().path == sourceLibrary.path,
                  let original = LinkedFolderDestinationIdentity.read(old),
                  let created = LinkedFolderDestinationIdentity.read(new) else { return }
            copies[old.lastPathComponent] = .init(source: original, destination: created)
        }, onProgress: progress)
        for item in StorageLocation.movedItems {
            try copier.mirror(source.appendingPathComponent(item), to: staging.appendingPathComponent(item))
        }
        if prepared != nil {
            // Only the final reconciliation has both sides of the app-owned move.
            for (id, copy) in copies {
                try Task.checkCancellation()
                WorkshopOrigin.preserveOnMove(id, from: sourceLibrary, to: stagedLibrary, copy: copy)
            }
        }
        return copies
    }

    /// Removes a prepared move and what it copied.
    func cancelPending() throws {
        guard let pending else { return }
        let root = pending.target?.url ?? support
        Self.discardTarget(root: root, pending: pending)
        try FileManager.default.removeItem(at: support.appendingPathComponent(Self.pendingFileName))
    }

    /// Removes a prepared copy, and the chosen folder's marker and the folder itself when nothing
    /// else is in it. A drive that is not connected is left alone.
    private static func discardTarget(root: URL, pending: Pending) {
        guard let actual = LinkedFolderDestinationIdentity.read(root),
              pending.targetDirectory == nil || pending.targetDirectory == actual else { return }
        if let target = pending.target, StorageLocation.marker(at: root) != target.id { return }
        let staging = root.appendingPathComponent(stagingName, isDirectory: true)
        if let expected = pending.stagingDirectory, LinkedFolderDestinationIdentity.read(staging) == expected {
            try? FileManager.default.removeItem(at: staging)
        }
        guard pending.target != nil else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(StorageLocation.markerName))
        if isEmptyDirectory(root) { try? removeEmptyDirectory(root) }
    }

    // MARK: Finishing at launch

    /// Finishes a prepared move. Called once, before anything reads the library. Nil when no move
    /// was waiting; a failure is recorded for Settings › Storage and leaves the library where it was.
    @discardableResult
    static func applyPending(support: URL = ClientPaths.supportURL, beforeCommit: (() throws -> Void)? = nil) -> Result<Report, Error>? {
        let service = StorageMoveService(support: support)
        guard let pending = service.pending else {
            // An unreadable record cannot be finished; it must not wait forever either.
            let file = support.appendingPathComponent(pendingFileName)
            if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
            return nil
        }
        defer {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(pendingFileName))
            ClientPaths.reloadStorageLocation()
        }
        do {
            try service.finish(pending, beforeCommit: beforeCommit)
            return .success(Report(target: pending.target))
        } catch {
            AppLog.error("storage move: \(error.localizedDescription)")
            if let data = try? JSONEncoder().encode(error.localizedDescription) {
                try? data.write(to: support.appendingPathComponent(failureFileName), options: .atomic)
            }
            return .failure(error)
        }
    }

    private func finish(_ pending: Pending, beforeCommit: (() throws -> Void)?) throws {
        let source = URL(fileURLWithPath: pending.source, isDirectory: true)
        let root = pending.target?.url ?? support
        let current: URL? = switch StorageLocation.resolve(support: support) {
        case .support: support
        case .chosen(let url): url
        case .unavailable: nil
        }
        guard let destination = try Self.directory(at: root),
              pending.targetDirectory == nil || pending.targetDirectory == destination else { throw Self.changedFolder }
        // The last launch committed and stopped before it could clear the record.
        if let current, Self.canonical(current) == Self.canonical(root), Self.canonical(root) != Self.canonical(source) {
            guard try StorageLocation.choice(support: support) == pending.target else {
                throw StorageMoveError(String(localized: "The wallpaper library was not moved: it is no longer where the move started from."))
            }
            retire(pending, in: source)
            return
        }
        guard let current, Self.canonical(current) == Self.canonical(source) else {
            Self.discardTarget(root: root, pending: pending)
            throw StorageMoveError(String(localized: "The wallpaper library was not moved: it is no longer where the move started from."))
        }
        if let target = pending.target, StorageLocation.marker(at: root) != target.id {
            throw StorageMoveError(String(localized: "The wallpaper library was not moved: “\(target.path)” was not available. Connect the drive and choose the folder again."))
        }
        var record = pending
        let sourceContainers: [String: LinkedFolderDestinationIdentity]
        do {
            try requireNoInterruptedRestore()
            guard let original = try Self.directory(at: source),
                  pending.sourceDirectory == nil || pending.sourceDirectory == original else { throw Self.changedFolder }
            record.sourceDirectory = original
            sourceContainers = try Self.checkContainers(in: source)
            try Self.checkContainers(in: root)
        } catch {
            Self.discardTarget(root: root, pending: pending)
            throw error
        }
        let staging = root.appendingPathComponent(Self.stagingName, isDirectory: true)
        var moves: [(from: URL, to: URL, directory: LinkedFolderDestinationIdentity)] = []
        do {
            let from = pending.copied ? staging : source
            var copiedWallpapers: [String: LinkedFolderStore.CopiedDirectory] = [:]
            if pending.copied {
                guard let actual = try Self.directory(at: staging),
                      pending.stagingDirectory == nil || pending.stagingDirectory == actual else { throw Self.changedFolder }
                try Self.checkContainers(in: staging)
                // The library as it is now: what changed since the copy was prepared.
                copiedWallpapers = try copyItems(from: source, to: staging, prepared: pending.copiedWallpapers ?? [:])
            }
            for item in StorageLocation.movedItems {
                let original = from.appendingPathComponent(item)
                guard let directory = try Self.directory(at: original) else {
                    if sourceContainers[item] != nil { throw Self.changedFolder }
                    continue
                }
                let destination = root.appendingPathComponent(item)
                if Self.isEmptyDirectory(destination) { try Self.removeEmptyDirectory(destination) }
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.rename(original, to: destination)
                moves.append((original, destination, directory))
            }
            try LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
                .prepareRelocation(copiedWallpapers, from: source.appendingPathComponent("Library"),
                                   to: root.appendingPathComponent("Library"), target: pending.target)
            if pending.copied {
                // The running app could have added or replaced whole folders since
                // preparation. Persist the final copy's identities before switching.
                record.targetDirectory = destination
                record.retirement = .init(originals: sourceContainers, published: try Self.checkContainers(in: root))
                try writePending(record)
            }
            // The commit: from here on the library is the new one.
            try beforeCommit?()
            guard LinkedFolderDestinationIdentity.read(root) == destination,
                  pending.target == nil || StorageLocation.marker(at: root) == pending.target?.id,
                  moves.allSatisfy({ LinkedFolderDestinationIdentity.read($0.to) == $0.directory })
            else { throw Self.changedFolder }
            if pending.copied {
                guard LinkedFolderDestinationIdentity.read(source) == record.sourceDirectory,
                      try Self.checkContainers(in: root) == record.retirement?.published,
                      try Self.checkContainers(in: source) == sourceContainers else { throw Self.changedFolder }
            }
            try StorageLocation.write(pending.target, support: support)
        } catch {
            // A replacement that arrived just before the commit is neither ours
            // to move back nor part of the staging tree that can be discarded.
            for move in moves.reversed() where LinkedFolderDestinationIdentity.read(move.to) == move.directory {
                try? Self.rename(move.to, to: move.from)
            }
            Self.discardTarget(root: root, pending: pending)
            throw error
        }
        if pending.copied, let expected = pending.stagingDirectory, LinkedFolderDestinationIdentity.read(staging) == expected {
            try? FileManager.default.removeItem(at: staging)
        }
        retire(record, in: source)
        AppLog.info("storage move: the library is now in \(root.path)")
    }

    private struct RetiredCopy: Codable {
        let path: String
        let directory: LinkedFolderDestinationIdentity
    }

    /// Moves the old copy aside in one rename per item, so what is left is never mistaken for a
    /// library, and lists it for `removeRetiredCopies`.
    private func retire(_ record: Pending, in root: URL) {
        // A stale pending record can outlive retirement. Never adopt whatever
        // appeared at an old path, including when replaying a legacy record.
        guard record.copied, let source = record.sourceDirectory, let target = record.targetDirectory,
              let retirement = record.retirement else { return }
        let published = record.target?.url ?? support
        func matches(_ item: String, in folder: URL, expected: [String: LinkedFolderDestinationIdentity]) -> Bool {
            guard let identity = expected[item] else { return false }
            if item.hasPrefix("Downloads/") {
                guard let parent = expected["Downloads"],
                      LinkedFolderDestinationIdentity.read(folder.appendingPathComponent("Downloads")) == parent else { return false }
            }
            return LinkedFolderDestinationIdentity.read(folder.appendingPathComponent(item)) == identity
        }
        let retired = root.appendingPathComponent(Self.retiredPrefix + UUID().uuidString, isDirectory: true)
        for item in StorageLocation.movedItems {
            guard let expected = retirement.originals[item],
                  LinkedFolderDestinationIdentity.read(published) == target,
                  matches(item, in: published, expected: retirement.published),
                  LinkedFolderDestinationIdentity.read(root) == source,
                  matches(item, in: root, expected: retirement.originals) else { continue }
            let original = root.appendingPathComponent(item)
            do {
                let destination = retired.appendingPathComponent(item)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.rename(original, to: destination)
                // A change during the rename must not put a replacement on
                // the background deletion list.
                guard LinkedFolderDestinationIdentity.read(destination) == expected else {
                    try? Self.rename(destination, to: original)
                    return
                }
            } catch {
                AppLog.warn("storage move: the old \(item) stays in \(root.path): \(error.localizedDescription)")
            }
        }
        guard let identity = LinkedFolderDestinationIdentity.read(retired) else { return }
        var list = Self.retiredList(support: support)
        list.append(RetiredCopy(path: retired.path, directory: identity))
        Self.writeRetiredList(list, support: support)
    }

    /// Deletes the old copies a finished move left. Slow on a large library, so it runs in the
    /// background after launch; what it does not finish is deleted at a later launch.
    static func removeRetiredCopies(support: URL) {
        var remaining: [RetiredCopy] = []
        for copy in retiredList(support: support) {
            let path = copy.path
            let url = URL(fileURLWithPath: path, isDirectory: true)
            // Only ever a folder this type named; a drive that is not connected waits.
            guard url.lastPathComponent.hasPrefix(retiredPrefix),
                  UUID(uuidString: String(url.lastPathComponent.dropFirst(retiredPrefix.count))) != nil else { continue }
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else {
                remaining.append(copy)
                continue
            }
            guard LinkedFolderDestinationIdentity.read(url) == copy.directory else { continue }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                AppLog.warn("storage move: could not delete the old copy in \(path): \(error.localizedDescription)")
                remaining.append(copy)
            }
        }
        writeRetiredList(remaining, support: support)
    }

    private static func retiredList(support: URL) -> [RetiredCopy] {
        // Legacy path-only entries cannot prove ownership after a relaunch.
        // Leave those folders in place instead of adopting the current occupant.
        guard let data = try? Data(contentsOf: support.appendingPathComponent(retiredListName)),
              let list = try? JSONDecoder().decode([RetiredCopy].self, from: data) else { return [] }
        return list
    }

    private static func writeRetiredList(_ list: [RetiredCopy], support: URL) {
        let file = support.appendingPathComponent(retiredListName)
        if list.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: Paths

    private static var changedFolder: StorageMoveError {
        StorageMoveError(String(localized: "A library or download folder changed or could not be verified. Check the folders and try the move again."))
    }

    /// Distinguish a missing directory from a link (including a dangling link)
    /// or a directory whose identity cannot be verified on this volume.
    private static func directory(at url: URL) throws -> LinkedFolderDestinationIdentity? {
        if let identity = LinkedFolderDestinationIdentity.read(url) { return identity }
        guard LinkedFolderRemoval.isAbsent(url) == true else { throw changedFolder }
        return nil
    }

    /// Downloads is an intermediate path in two independent mirror operations.
    /// Checking only the leaves would let a replaced parent redirect either copy.
    @discardableResult
    private static func checkContainers(in root: URL) throws -> [String: LinkedFolderDestinationIdentity] {
        var directories: [String: LinkedFolderDestinationIdentity] = [:]
        for item in ["Downloads"] + StorageLocation.movedItems {
            directories[item] = try directory(at: root.appendingPathComponent(item))
        }
        return directories
    }

    private static func interruptedCopy(at root: URL, target: StorageLocation?) throws -> LinkedFolderDestinationIdentity? {
        let staging = root.appendingPathComponent(stagingName, isDirectory: true)
        let identity = try directory(at: staging)
        if target == nil && identity == nil { return nil }
        let markedRoot = target == nil ? staging : root
        let marker = markedRoot.appendingPathComponent(StorageLocation.markerName)
        if identity == nil && LinkedFolderRemoval.isAbsent(marker) == true { return nil }
        var info = stat()
        guard lstat(marker.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 128,
              let text = StorageLocation.marker(at: markedRoot), UUID(uuidString: text) != nil
        else { throw changedFolder }
        if identity != nil {
            guard isEmptyDirectory(staging, allowing: ["Library", "Downloads", StorageLocation.markerName])
            else { throw changedFolder }
            try checkContainers(in: staging)
        }
        return identity
    }

    /// A newly arrived file must block a rename, even if the preceding
    /// directory listing was empty. Never recursively remove a destination.
    private static func removeEmptyDirectory(_ url: URL) throws {
        guard LinkedFolderDestinationIdentity.read(url) != nil else { throw changedFolder }
        let finder = url.appendingPathComponent(".DS_Store")
        var info = stat()
        if lstat(finder.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG { _ = unlink(finder.path) }
        guard rmdir(url.path) == 0 else { throw changedFolder }
    }

    /// Renames without replacing: a folder already at `destination` is an error, never overwritten.
    private static func rename(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            throw StorageMoveError(String(localized: "Could not move “\(source.lastPathComponent)” into place: \(String(cString: strerror(code)))."))
        }
    }

    static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func contains(_ url: URL, in root: URL) -> Bool {
        url.path == root.path || url.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
    }

    /// A folder that holds nothing but Finder's `.DS_Store` and the names in `allowing`.
    private static func isEmptyDirectory(_ url: URL, allowing: Set<String> = []) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        return names.allSatisfy { $0 == ".DS_Store" || allowing.contains($0) }
    }
}

struct StorageMoveError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// What a move needs to know about the disk holding a folder.
struct StorageVolume: Equatable, Sendable {
    var identifier: UInt64
    var isLocal: Bool
    var isReadOnly: Bool
    var supportsExclusiveRenaming: Bool
    var supportsHardLinks: Bool
    var availableBytes: Int64?
}

protocol StorageVolumeInspecting: Sendable {
    func volume(of url: URL) throws -> StorageVolume
}

struct FileSystemVolumes: StorageVolumeInspecting {
    func volume(of url: URL) throws -> StorageVolume {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw StorageMoveError(String(localized: "Could not read the disk that holds “\(url.path)”."))
        }
        // A fresh URL value: resource values are cached on the value that read them.
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
            .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeSupportsExclusiveRenamingKey, .volumeSupportsHardLinksKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        let important = values.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
        return StorageVolume(
            identifier: UInt64(UInt32(bitPattern: info.st_dev)),
            isLocal: values.volumeIsLocal ?? false,
            isReadOnly: values.volumeIsReadOnly ?? true,
            supportsExclusiveRenaming: values.volumeSupportsExclusiveRenaming ?? false,
            supportsHardLinks: values.volumeSupportsHardLinks ?? false,
            availableBytes: important ?? values.volumeAvailableCapacity.map(Int64.init))
    }
}
