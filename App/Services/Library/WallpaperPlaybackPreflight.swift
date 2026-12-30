import Foundation

/// The checks a library wallpaper passes before any display changes to it: a video needs a
/// readable, non-empty file in a format something can play, a scene the shared Wallpaper
/// Engine resources, a web page its entry file. Other kinds pass.
enum WallpaperPlaybackPreflight {
    /// What keeps a wallpaper from playing, found before any display changes to it.
    enum Failure: LocalizedError, Equatable, Sendable {
        case undecodableVideo
        case missingSceneEntry
        case missingSceneAssets
        case missingWebEntry
        case timedOut

        var errorDescription: String? {
            switch self {
            case .undecodableVideo:
                return String(localized: "This video cannot be decoded. Import a complete, playable video file before applying it.")
            case .missingSceneEntry:
                return String(localized: "This wallpaper’s scene entry cannot be read: its scene package and its scene file are both missing or unreadable. The download may be incomplete, or the Workshop item is not a scene wallpaper. Choose Reinstall from Workshop… if you downloaded it, or import the original project again if you imported it.")
            case .missingSceneAssets:
                return String(localized: "This wallpaper is downloaded, but Wallpaper Engine’s shared scene resources are not installed. Choose Get shared resources in the wallpaper’s details, or go to Settings → Library & Steam.")
            case .missingWebEntry:
                return String(localized: "This web wallpaper’s entry page is missing. Import the complete project folder, including its HTML file, before applying it.")
            case .timedOut:
                return String(localized: "The wallpaper took too long to read. Check the drive or connection and try again.")
            }
        }
    }

    /// Largest `project.json` read; a manifest is a few kilobytes, so anything bigger is not one.
    static let manifestByteLimit = 16 * 1024 * 1024

    /// The two fields of `project.json` the checks need. Scenes alone have a default entry.
    struct Manifest: Equatable, Sendable {
        /// `type`, lowercased.
        var kind: String
        /// `file`, relative to the project folder.
        var entry: String

        init(data: Data) throws {
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            kind = (object["type"] as? String ?? "").lowercased()
            if kind == "scene" {
                guard let declared = SceneEntryPaths.manifestEntry(in: object) else { throw Failure.missingSceneEntry }
                entry = declared
            } else {
                entry = object["file"] as? String ?? ""
            }
        }

        /// Reads `project.json` in `folder`, refusing one larger than `manifestByteLimit`.
        init(folder: URL) throws {
            let url = folder.appendingPathComponent("project.json")
            let project = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard project.isDirectory == true, project.isSymbolicLink != true else {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSURLErrorKey: folder])
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSURLErrorKey: url])
            }
            if size > WallpaperPlaybackPreflight.manifestByteLimit {
                throw CocoaError(.fileReadTooLarge, userInfo: [NSURLErrorKey: url])
            }
            try self.init(data: Data(contentsOf: url))
        }
    }

    /// A volume can block past cancellation. Keep its place occupied until the actual
    /// operation returns, so retries cannot accumulate tasks or dispatch threads.
    @MainActor
    final class Probes {
        struct Project: Hashable, Sendable {
            let library: URL?
            let wallpaperID: String
        }

        fileprivate static let shared = Probes()
        static let maximumOutstanding = 4
        private let sleep: @Sendable (Duration) async throws -> Void
        fileprivate let readManifest: @Sendable (URL) throws -> Manifest
        private(set) var outstanding = Set<Project>()

        init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
             readManifest: @escaping @Sendable (URL) throws -> Manifest = { try Manifest(folder: $0) }) {
            self.sleep = sleep
            self.readManifest = readManifest
        }

        fileprivate func run<Value: Sendable>(
            for project: Project, location: NativeVideoStoragePolicy.Location,
            _ operation: @escaping @Sendable () async throws -> Value
        ) async throws -> Value {
            try Task.checkCancellation()
            let limit = NativeVideoStoragePolicy.metadataProbeDeadline(location)
            let outcome = await NativeVideoDeadline.race(limit, sleep: sleep) { [self] () -> Result<Value, Error> in
                guard !Task.isCancelled else { return .failure(CancellationError()) }
                guard outstanding.count < Self.maximumOutstanding,
                      outstanding.insert(project).inserted else { return .failure(Failure.timedOut) }
                defer { outstanding.remove(project) }
                do { return .success(try await operation()) }
                catch { return .failure(error) }
            }
            try Task.checkCancellation()
            switch outcome {
            case .value(let result): return try result.get()
            case .timedOut: throw Failure.timedOut
            case .cancelled: throw CancellationError()
            }
        }
    }

    private enum CheckedFiles: Sendable {
        case video(URL, NativeVideoStoragePolicy.Location)
        case scene(URL)
        case ready
    }

    /// Throws a `Failure`, or the error reading or parsing `project.json`, when the wallpaper
    /// `wallpaperID` in `library` cannot be played. `videoFormat` reads a video file's format; one
    /// nothing plays is a `WallpaperActionError`, which the activation log records as refused.
    /// Before a scene, points the renderer at the shared resources it was checked against.
    @MainActor
    static func check(
        wallpaperID: String,
        library: URL? = nil,
        probes supplied: Probes? = nil,
        videoFormat: @escaping @Sendable (URL) async -> VideoFormatSupport.Verdict
    ) async throws {
        let probes = supplied ?? .shared
        let project = Probes.Project(library: library, wallpaperID: wallpaperID)
        let files: CheckedFiles = try await probes.run(for: project, location: .unknown) { [read = probes.readManifest] in
            try await NativeVideoDeadline.readBlocking {
                guard !wallpaperID.isEmpty, wallpaperID != ".", wallpaperID != "..",
                      !wallpaperID.contains("/"), !wallpaperID.contains("\\"), !wallpaperID.contains("\0") else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                // Even the first lookup of a custom library can read its storage location.
                let folder = (library ?? ClientPaths.libraryURL).appendingPathComponent(wallpaperID, isDirectory: true)
                return try checkFiles(folder: folder, manifest: read(folder))
            }
        }
        switch files {
        case .video(let file, let location):
            let verdict = try await probes.run(for: project, location: location) { await videoFormat(file) }
            // A transient read failure is not a format refusal. A deadline, on the
            // other hand, already threw above, before any assignment could change.
            if let message = VideoFormatSupport.message(for: verdict) {
                throw WallpaperActionError(message: message)
            }
        case .scene(let assets):
            // Only the winning read may alter the renderer's environment.
            ClientPaths.exportAssetsRoot(assets)
        case .ready: break
        }
    }

    private static func checkFiles(folder: URL, manifest: Manifest) throws -> CheckedFiles {
        switch manifest.kind {
        case "video":
            guard let file = readableEntry(manifest.entry, in: folder) else {
                throw Failure.undecodableVideo
            }
            return .video(file, NativeVideoStoragePolicy.classify(NativeVideoStoragePolicy.facts(of: file)))
        case "scene":
            return .scene(try checkScene(folder: folder, entry: manifest.entry))
        case "web":
            guard readableEntry(manifest.entry, in: folder) != nil else {
                throw Failure.missingWebEntry
            }
        default: break
        }
        return .ready
    }

    /// Check the actual file the host will read, including the scene renderer's
    /// extension substitution. An existing directory or an external file is not an entry.
    static func readableEntry(_ path: String, in folder: URL) -> URL? {
        guard !path.contains("\0"),
              let file = WebWallpaperProtocol.canonicalEntryURL(projectURL: folder, entryFile: path),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0,
              FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return file
    }

    /// A scene plays from the content the renderer resolves from its entry, so an item that keeps a
    /// program there, or whose download is incomplete, is refused before any display changes.
    private static func checkScene(folder: URL, entry: String) throws -> URL {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let declared = root.appendingPathComponent(entry).resolvingSymlinksInPath().standardizedFileURL
        guard declared.path.hasPrefix(root.path + "/") else { throw Failure.missingSceneEntry }
        let resolved = SceneEntryPaths.resolved(for: entry, in: folder)
        guard readableEntry(resolved.package, in: folder) != nil
                || resolved.description.flatMap({ readableEntry($0, in: folder) }) != nil else {
            throw Failure.missingSceneEntry
        }
        let assets = ClientPaths.assetsURL
        guard ClientPaths.hasSceneAssets(at: assets) else { throw Failure.missingSceneAssets }
        return assets
    }
}
