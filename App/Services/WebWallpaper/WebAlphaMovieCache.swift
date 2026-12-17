import Foundation
import WallpaperMedia
import os

/// Cancelling a synchronous file read cannot make it return. Give each page
/// an independent deadline, including time in the shared encoder queue.
/// Let the cache retain the encoder slot until its worker actually finishes.
enum WebAlphaMovieDeadline {
    // A volume may ignore cancellation. Keep sync reads off the Swift
    // executor that delivers the deadlines, including on first validation.
    private static let inputs: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func read<Value: Sendable>(
        within timeout: Duration = .seconds(30), _ body: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let (answers, sink) = AsyncStream<Result<Value, Error>>.makeStream()
        let read = BlockOperation {
            sink.yield(Result(catching: body))
            sink.finish()
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            sink.finish()
        }
        defer { timer.cancel(); read.cancel(); sink.finish() }
        inputs.addOperation(read)
        var replies = answers.makeAsyncIterator()
        let answer = await replies.next()
        try Task.checkCancellation()
        guard let answer else { throw URLError(.timedOut) }
        return try answer.get()
    }

    static func wait<Value: Sendable>(
        for timeout: Duration,
        lastProgress: @escaping @Sendable () -> ContinuousClock.Instant? = { nil },
        operation: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let (results, sink) = AsyncStream<Value>.makeStream()
        let worker = Task.detached(priority: .userInitiated) {
            if let value = await operation() { sink.yield(value) }
            sink.finish()
        }
        let timer = Task {
            var deadline = ContinuousClock.now + timeout
            while true {
                try await Task.sleep(until: deadline, clock: .continuous)
                guard let update = lastProgress(), update + timeout > .now else { break }
                deadline = update + timeout
            }
            sink.finish()
        }
        defer { timer.cancel(); worker.cancel(); sink.finish() }
        var next = results.makeAsyncIterator()
        return await next.next()
    }
}

/// Only files discovered inside this project may supply a movie to its web view.
/// Header inspection stops at the first cluster. Indexing and decoding wait for
/// an actual video request, even for projects with many clips.
struct WebAlphaSource: Sendable {
    let token = UUID().uuidString + ".mov"
    let url: URL
    let documentURL: URL
    let stamp: VideoFileStamp

    var key: String { DerivedVideoCache.name(path: url.path, stamp: stamp) }

    func validate() throws {
        guard url.resolvingSymlinksInPath().path == url.path, try VideoFileStamp(url: url) == stamp else {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }

    /// A synchronous file read can outlive its cancellation. Start the page
    /// without routes on timeout and never wait for a stuck probe to unwind.
    static func scan(
        in project: URL, timeout: Duration = .seconds(1),
        inspect: @escaping @Sendable (URL) async -> [WebAlphaSource] = { discover(in: $0) }
    ) async -> [WebAlphaSource] {
        await WebAlphaMovieDeadline.wait(for: timeout) { await inspect(project) } ?? []
    }

    static func discover(in project: URL) -> [WebAlphaSource] {
        let root = project.resolvingSymlinksInPath().standardizedFileURL
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey]
        guard let children = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var result: [WebAlphaSource] = []
        for case let file as URL in children.prefix(16_384) {
            if Task.isCancelled { return [] }
            if result.count >= 512 { break }
            guard file.pathExtension.lowercased() == "webm" else { continue }
            let resolved = file.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.pathComponents.starts(with: root.pathComponents),
                  let info = try? file.resourceValues(forKeys: Set(keys)),
                  info.isRegularFile == true, info.isSymbolicLink != true,
                  let stamp = try? VideoFileStamp(url: resolved), stamp.size > 0, stamp.size <= 512 << 20,
                  WebMFile.isVP9Alpha(at: resolved) else { continue }
            let components = resolved.pathComponents.dropFirst(root.pathComponents.count)
            let name = components.reduce(project) { $0.appendingPathComponent($1) }
            result.append(WebAlphaSource(url: resolved, documentURL: name, stamp: stamp))
        }
        return result
    }
}

/// Immutable once published. An open reader can finish even if the on-disk
/// copy is purged. Serial reads keep overlapping WebKit ranges independent.
actor WebAlphaMovieFile {
    nonisolated let length: Int
    private let file: FileHandle

    init(url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        length = Int(try file.seekToEnd())
        guard length > 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    func read(_ range: Range<Int>) throws -> Data {
        try Task.checkCancellation()
        try file.seek(toOffset: UInt64(range.lowerBound))
        guard let data = try file.read(upToCount: range.count), data.count == range.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }
}

/// One encoder at a time across Preview and desktop pages. Independent readers
/// of the same clip share the work. Rendered movies never enter the project.
actor WebAlphaMovieCache {
    static let shared = WebAlphaMovieCache()
    typealias Convert = @Sendable (URL, URL, @escaping @Sendable () -> Void) async throws -> Void
    private let directory: URL
    private let convert: Convert
    private let budget: Int
    private let capacity: @Sendable (URL) -> Int64?
    private struct Job {
        let task: Task<WebAlphaMovieFile, Error>
        var clients: Set<UUID>
    }
    private struct Reader {
        weak var file: WebAlphaMovieFile?
    }
    private var readers: [String: Reader] = [:]
    private var jobs: [String: Job] = [:]
    var pendingConversionCount: Int { jobs.count }
    // Wait for the encoder slot, without holding on to the previous task's
    // movie. A released movie must be evictable when the next copy is ready.
    private var encoderBusy = false
    private var waiting: [(key: String, ready: CheckedContinuation<Void, Error>)] = []
    private var activeScratch: String?
    // There is only one active encoder. Its progress can be read without
    // waiting for the cache actor, which may itself be inside a file read.
    private let progress = OSAllocatedUnfairLock<(key: String, time: ContinuousClock.Instant)?>(initialState: nil)

    init(directory: URL = ClientPaths.cacheURL.appendingPathComponent("WebAlphaMovies-v1", isDirectory: true),
         budget: Int = 512 << 20,
         capacity: @escaping @Sendable (URL) -> Int64? = DerivedVideoCache.availableCapacity,
         convert: @escaping Convert = { try await WebVP9AlphaMovie.write(from: $0, to: $1, progress: $2) }) {
        self.directory = directory
        self.budget = budget
        self.capacity = capacity
        self.convert = convert
    }

    nonisolated func movieForPlayback(_ source: WebAlphaSource, idleTimeout: Duration) async -> WebAlphaMovieFile? {
        let key = source.key
        return await WebAlphaMovieDeadline.wait(for: idleTimeout, lastProgress: { [progress] in
            progress.withLock { $0?.key == key ? $0?.time : nil }
        }) {
            try? await self.movie(for: source)
        }
    }

    func movie(for source: WebAlphaSource) async throws -> WebAlphaMovieFile {
        try await WebAlphaMovieDeadline.read { try source.validate() }
        let key = source.key
        let target = directory.appendingPathComponent(key + ".mov")
        if let live = readers[key]?.file { return live }
        if let cached = try? WebAlphaMovieFile(url: target) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            readers[key] = Reader(file: cached)
            return cached
        }
        let id = UUID()
        let task: Task<WebAlphaMovieFile, Error>
        if let running = jobs[key] {
            task = running.task
            jobs[key]?.clients.insert(id)
        } else {
            guard pendingConversionCount < 12 else { throw WebVP9AlphaMovie.Failure.unsupported }
            task = Task(priority: .utility) {
                try await self.prepareInOrder(source, key: key, at: target)
            }
            jobs[key] = Job(task: task, clients: [id])
        }
        defer { release(id, for: key) }
        return try await withTaskCancellationHandler {
            let movie = try await task.value
            try Task.checkCancellation()
            return movie
        } onCancel: {
            Task { await self.release(id, for: key) }
        }
    }

    private func release(_ id: UUID, for key: String) {
        guard jobs[key]?.clients.remove(id) != nil, jobs[key]?.clients.isEmpty == true else { return }
        jobs.removeValue(forKey: key)?.task.cancel()
        if let index = waiting.firstIndex(where: { $0.key == key }) {
            waiting.remove(at: index).ready.resume(throwing: CancellationError())
        }
    }

    private func prepareInOrder(_ source: WebAlphaSource, key: String, at target: URL) async throws -> WebAlphaMovieFile {
        try Task.checkCancellation()
        if encoderBusy {
            try await withCheckedThrowingContinuation { waiting.append((key, $0)) }
        } else {
            encoderBusy = true
        }
        // AVAssetWriter may still be finalizing after cancellation. Only
        // the worker that owns this slot may pass it to the next caller.
        defer {
            if waiting.isEmpty { encoderBusy = false }
            else { waiting.removeFirst().ready.resume() }
        }
        try Task.checkCancellation()
        return try await prepare(source, at: target)
    }

    private func prepare(_ source: WebAlphaSource, at target: URL) async throws -> WebAlphaMovieFile {
        try await WebAlphaMovieDeadline.read { try source.validate() }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = trim(keeping: budget)
        guard let free = capacity(directory), free >= Int64(budget) + (512 << 20) else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let scratch = directory.appendingPathComponent(UUID().uuidString + ".partial.mov")
        activeScratch = scratch.lastPathComponent
        defer {
            activeScratch = nil
            try? files.removeItem(at: scratch)
        }
        let key = source.key
        let advanced: @Sendable () -> Void = { [progress] in
            progress.withLock { $0 = (key, .now) }
        }
        advanced()
        try await convert(source.url, scratch, advanced)
        try Task.checkCancellation()
        try await WebAlphaMovieDeadline.read { try source.validate() }
        let movie = try WebAlphaMovieFile(url: scratch)
        guard movie.length <= budget else { throw CocoaError(.fileWriteOutOfSpace) }
        let remaining = budget - movie.length
        guard trim(keeping: remaining).fits else { throw CocoaError(.fileWriteOutOfSpace) }
        try files.moveItem(at: scratch, to: target)
        readers[key] = Reader(file: movie)
        return movie
    }

    func removeUnused() -> Int64 { trim(keeping: 0).removed }

    private struct Copy {
        let url: URL
        let modified: Date
        let size: Int
        var interrupted: Bool { url.lastPathComponent.hasSuffix(".partial.mov") }
    }

    private func copies() -> [Copy] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard url.pathExtension == "mov", url.lastPathComponent != activeScratch,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize else { return nil }
            return Copy(url: url, modified: values.contentModificationDate ?? .distantPast, size: size)
        }
    }

    private func trim(keeping limit: Int) -> (removed: Int64, fits: Bool) {
        readers = readers.filter { $0.value.file != nil }
        let copies = copies()
        var used = copies.reduce(Int64(0)) { $0 + Int64($1.size) }
        let initial = used
        for copy in copies.sorted(by: { $0.modified < $1.modified }) {
            if !copy.interrupted && used <= limit { continue }
            let key = copy.url.deletingPathExtension().lastPathComponent
            guard readers[key]?.file == nil else { continue }
            if (try? FileManager.default.removeItem(at: copy.url)) != nil { used -= Int64(copy.size) }
        }
        return (initial - used, used <= limit)
    }
}
