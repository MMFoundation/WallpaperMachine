import CryptoKit
import Darwin
import Foundation

/// Manual cross-Mac Sync Folder service (Phase 1 Push / Pull with Conflict Preview).
///
/// Works with any user-chosen folder synced by iCloud Drive, Syncthing, Dropbox, OneDrive, SMB/NAS
/// or an external drive — with zero `DirectoryWatcher` write-loops, zero real-time store races,
/// and zero CloudKit entitlements.
///
/// Security & hygiene contract:
/// - Writes `WallpaperMachineSync.json` atomically via a same-directory temp file (`O_EXCL | O_NOFOLLOW`
///   + `fsync`) followed by atomic replacement so cloud sync daemons never upload half-written JSON.
/// - NEVER exports Steam/Pixiv credentials or sessions, `UserShortcutStore` or `app:`/`shortcut:`
///   values, media binaries, caches, logs, local folder bookmarks, or hardware/Space UUIDs.
/// - Detects evicted / un-downloaded iCloud Drive placeholders (`*.icloud` stubs and
///   `URLResourceValues.ubiquitousItemDownloadingStatus == .notDownloaded`) before opening files.
/// - Enforces `O_NOFOLLOW | S_IFREG`, an 8 MB max file size cap, linear pre-parse JSON depth & node
///   count bounds, strict top-level allowlists, schema version checks, numeric Workshop ID checks,
///   and strict per-field validation on every category.
struct SyncFolderService: Sendable {
    static let snapshotFileName = "WallpaperMachineSync.json"

    enum CloudFileState: Equatable, Sendable {
        case localOrReady
        case iCloudNotDownloaded
    }

    let supportRoot: URL
    let storageRoot: URL
    let limits: SyncFolderLimits
    /// Injectable iCloud status probe so unit tests can verify `ubiquitousItemDownloadingStatus`
    /// handling without requiring a live iCloud Drive container.
    let cloudStateInspector: @Sendable (URL) -> CloudFileState

    static let allowedTopLevelKeys: Set<String> = [
        "format", "schemaVersion", "exportedAt", "deviceName", "appVersion",
        "displays", "workshopItems", "favorites", "collections", "metadata",
        "playlists", "presets", "widgets", "layouts", "videoTrims", "sanitization",
    ]

    init(
        supportRoot: URL = ClientPaths.supportURL,
        storageRoot: URL? = nil,
        limits: SyncFolderLimits = .init(),
        cloudStateInspector: @escaping @Sendable (URL) -> CloudFileState = {
            SyncFolderService.defaultCloudState(at: $0)
        }
    ) {
        self.supportRoot = supportRoot.standardizedFileURL.resolvingSymlinksInPath()
        self.storageRoot = (storageRoot ?? supportRoot).standardizedFileURL.resolvingSymlinksInPath()
        self.limits = limits
        self.cloudStateInspector = cloudStateInspector
    }

    // MARK: - Strict Identifiers & Sanitizers

    /// Validates a portable wallpaper identifier (numeric Workshop ID or safe non-path identifier
    /// such as `pixiv-12345`). Refuses paths, traversal, URL/shortcut schemes, whitespace and control chars.
    static func isSafeWallpaperID(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.utf8.count <= 256,
              raw != ".", raw != "..",
              !raw.hasPrefix("~"),
              !raw.contains("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.contains(".."), !raw.contains("\0"),
              !raw.contains(where: \.isNewline),
              !raw.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw
        else { return false }
        return true
    }

    /// Validates an internal record identifier (collection ID, plan ID, layout ID, display slot).
    static func isSafeIdentifier(_ raw: String, limit: Int = 128) -> Bool {
        !raw.isEmpty && raw.utf8.count <= limit && raw != "." && raw != ".."
            && !raw.contains("/") && !raw.contains("\\") && !raw.contains("\0")
            && !raw.contains(where: \.isNewline)
    }

    /// Nonisolated equivalent of `WallpaperCollectionStore.validatedName` (1...128 characters,
    /// single line, no NUL bytes), safe to call off the main actor.
    static func validatedRecordName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128,
              !trimmed.contains(where: { $0.isNewline || $0 == "\0" })
        else { return nil }
        return trimmed
    }

    /// Returns true if `raw` is a machine-local `app:` or `shortcut:` binding value (which must
    /// NEVER be exported into or accepted from a synced snapshot).
    static func isUserShortcutBindingValue(_ raw: String) -> Bool {
        if UserShortcutTarget(rawValue: raw) != nil { return true }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix(UserShortcutTarget.applicationPrefix)
            || lowered.hasPrefix(UserShortcutTarget.shortcutPrefix)
    }

    static func sanitizedSingleLine(_ raw: String, limit: Int, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        return String(cleaned.prefix(limit))
    }

    /// Validates that `folder` is an existing directory outside WallpaperMachine's own support and
    /// library storage folders.
    func validateSyncFolder(_ folder: URL) throws -> URL {
        let resolved = folder.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw SyncFolderFailure.invalidFolder(
                String(localized: "Choose an existing folder for syncing.")
            )
        }
        guard !PortableSetupCodec.contains(resolved, in: supportRoot),
              !PortableSetupCodec.contains(resolved, in: storageRoot)
        else {
            throw SyncFolderFailure.invalidFolder(
                String(localized: "Choose a sync folder outside WallpaperMachine’s support and library folders.")
            )
        }
        return resolved
    }

    // MARK: - iCloud Evicted Placeholder Detection

    /// Default probe combining `.icloud` placeholder stub detection and `URLResourceValues`
    /// ubiquitous download state checks.
    static func defaultCloudState(at snapshotURL: URL) -> CloudFileState {
        let directory = snapshotURL.deletingLastPathComponent()
        let fileName = snapshotURL.lastPathComponent
        let fm = FileManager.default

        let canonicalStub = directory.appendingPathComponent(".\(fileName).icloud")
        if fm.fileExists(atPath: canonicalStub.path), !fm.fileExists(atPath: snapshotURL.path) {
            return .iCloudNotDownloaded
        }
        if !fm.fileExists(atPath: snapshotURL.path),
           let entries = try? fm.contentsOfDirectory(atPath: directory.path),
           entries.contains(where: { $0.hasSuffix(".\(fileName).icloud") || $0 == ".\(fileName).icloud" })
        {
            return .iCloudNotDownloaded
        }

        if let values = try? snapshotURL.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
        ]), values.isUbiquitousItem == true {
            if values.ubiquitousItemDownloadingStatus == .notDownloaded {
                return .iCloudNotDownloaded
            }
            if values.ubiquitousItemIsDownloading == true,
               values.ubiquitousItemDownloadingStatus != .current,
               values.ubiquitousItemDownloadingStatus != .downloaded
            {
                return .iCloudNotDownloaded
            }
        }
        return .localOrReady
    }

    // MARK: - Atomic Push & Pull Entry Points

    /// Atomically pushes `WallpaperMachineSync.json` into `folder` via a same-directory temporary
    /// file (`O_EXCL | O_NOFOLLOW` + `fsync`) and atomic swap so cloud sync daemons never observe
    /// a half-written JSON file.
    @discardableResult
    func push(to folder: URL, state: SyncFolderLocalState) throws -> SyncFolderPushReport {
        try Task.checkCancellation()
        let resolvedFolder = try validateSyncFolder(folder)
        let built = try buildSnapshot(from: state)
        try Task.checkCancellation()

        let destination = resolvedFolder.appendingPathComponent(Self.snapshotFileName)
        try writeAtomically(built.data, to: destination)

        return SyncFolderPushReport(
            snapshotURL: destination,
            exportedAt: built.snapshot.exportedAt,
            byteCount: built.data.count,
            digest: WallpaperBackupFiles.digest(built.data),
            workshopItemCount: built.snapshot.workshopItems.count,
            favoritesCount: built.snapshot.favorites.count,
            collectionsCount: built.snapshot.collections.count,
            metadataCount: built.snapshot.metadata.count,
            playlistsCount: built.snapshot.playlists.count,
            presetsCount: built.snapshot.presets.count,
            widgetsCount: built.snapshot.widgets.count,
            layoutsCount: built.snapshot.layouts.count,
            videoTrimsCount: built.snapshot.videoTrims.count,
            sanitization: built.sanitization,
            notes: built.notes
        )
    }

    /// Lightweight inspection of `WallpaperMachineSync.json` in `folder` for UI status display.
    /// Checks iCloud placeholder status before opening so evicted files never hang.
    func inspectFolderSummary(at folder: URL) -> SyncFolderRemoteSummary {
        let resolvedFolder: URL
        do {
            resolvedFolder = try validateSyncFolder(folder)
        } catch {
            return .unreadable(error.localizedDescription)
        }
        let snapshotURL = resolvedFolder.appendingPathComponent(Self.snapshotFileName)
        if cloudStateInspector(snapshotURL) == .iCloudNotDownloaded {
            return .iCloudNotDownloaded
        }
        var status = stat()
        if lstat(snapshotURL.path, &status) != 0 {
            if errno == ENOENT { return .missingSnapshot }
            return .unreadable(String(localized: "The sync snapshot could not be read."))
        }
        do {
            let data = try readRegularFile(at: snapshotURL)
            let (snapshot, _) = try parseAndValidate(data: data)
            return .available(
                .init(
                    deviceName: snapshot.deviceName,
                    exportedAt: snapshot.exportedAt,
                    appVersion: snapshot.appVersion,
                    byteCount: data.count,
                    workshopItemCount: snapshot.workshopItems.count,
                    digest: WallpaperBackupFiles.digest(data)
                )
            )
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// Strictly reads and validates `WallpaperMachineSync.json` in `folder` and computes a full
    /// per-category diff & conflict preview against `localState`.
    func previewPull(from folder: URL, localState: SyncFolderLocalState) throws -> SyncFolderPullPreview {
        try Task.checkCancellation()
        let resolvedFolder = try validateSyncFolder(folder)
        let snapshotURL = resolvedFolder.appendingPathComponent(Self.snapshotFileName)

        if cloudStateInspector(snapshotURL) == .iCloudNotDownloaded {
            throw SyncFolderFailure.iCloudFileNotDownloaded(fileName: Self.snapshotFileName)
        }

        var status = stat()
        if lstat(snapshotURL.path, &status) != 0 {
            if errno == ENOENT { throw SyncFolderFailure.snapshotNotFound }
            throw SyncFolderFailure.unsafeFile(
                String(localized: "WallpaperMachineSync.json must be a regular file, not a symbolic link or folder.")
            )
        }

        let data = try readRegularFile(at: snapshotURL)
        return try previewPull(data: data, folderURL: resolvedFolder, localState: localState)
    }

    func previewPull(
        data: Data,
        folderURL: URL,
        localState: SyncFolderLocalState
    ) throws -> SyncFolderPullPreview {
        let validated = try parseAndValidate(data: data)
        let snapshot = validated.snapshot

        let allWorkshopItems = Self.allReferencedWorkshopItems(in: snapshot)
        let installed = allWorkshopItems.filter { localState.installedWallpaperIDs.contains($0.id) }
        let missing = allWorkshopItems.filter { !localState.installedWallpaperIDs.contains($0.id) }

        let sourceDisplays = Self.allReferencedDisplays(in: snapshot)
        let suggested = SetupPackService.suggestDisplayMapping(
            sourceDisplays: sourceDisplays,
            targetDisplays: localState.displays
        )
        let diffs = Self.computeDiffs(
            snapshot: snapshot,
            localState: localState,
            suggestedDisplayMapping: suggested
        )

        var notes = validated.importWarnings
        if let sanitization = snapshot.sanitization {
            notes.append(contentsOf: Self.sanitizationNotes(for: sanitization))
        }

        return SyncFolderPullPreview(
            folderURL: folderURL,
            snapshot: snapshot,
            byteCount: data.count,
            digest: WallpaperBackupFiles.digest(data),
            categoryDiffs: diffs,
            installedWorkshopItems: installed,
            missingWorkshopItems: missing,
            sourceDisplays: sourceDisplays,
            suggestedDisplayMapping: suggested,
            notes: notes
        )
    }

    private func writeAtomically(_ data: Data, to destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        let fm = FileManager.default

        var existingStat = stat()
        let destinationExists: Bool
        if lstat(destination.path, &existingStat) == 0 {
            guard (existingStat.st_mode & S_IFMT) == S_IFREG else {
                throw SyncFolderFailure.unsafeFile(
                    String(localized: "WallpaperMachineSync.json must be a regular file, not a symbolic link or folder.")
                )
            }
            destinationExists = true
        } else if errno == ENOENT {
            destinationExists = false
        } else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let tempURL = directory.appendingPathComponent(".\(Self.snapshotFileName).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        let descriptor = open(
            tempURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()

        if destinationExists {
            _ = try fm.replaceItemAt(destination, withItemAt: tempURL, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: tempURL, to: destination)
        }
    }
}
