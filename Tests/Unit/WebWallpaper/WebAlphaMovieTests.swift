import AVFoundation
import VideoToolbox
import WallpaperMedia
import XCTest
@testable import WallpaperMachine

final class WebAlphaMovieTests: XCTestCase {
    private var root: URL!
    private var project: URL!
    private var clip: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        project = root.appendingPathComponent("web project", isDirectory: true)
        let folder = project.appendingPathComponent("movies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        clip = folder.appendingPathComponent("cover 天.WEBM").resolvingSymlinksInPath().standardizedFileURL
        try XCTUnwrap(Data(base64Encoded: WebAlphaMovieScript.probe, options: .ignoreUnknownCharacters)).write(to: clip)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testOnlyLocalAlphaMoviesAreRouted() throws {
        try WebMFixture.vp9.write(to: project.appendingPathComponent("opaque.webm"))
        try WebMFixture.vp9Opus.write(to: project.appendingPathComponent("sound.webm"))
        try Data("unreadable movie".utf8).write(to: project.appendingPathComponent("invalid.webm"))
        let sibling = root.appendingPathComponent("outside.webm")
        try FileManager.default.copyItem(at: clip, to: sibling)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("link.webm"), withDestinationURL: sibling)
        let files = WebAlphaSource.discover(in: project)
        XCTAssertEqual(files.map(\.url.path), [clip.path])
        try XCTUnwrap(files.first).validate()
        try FileManager.default.removeItem(at: clip)
        try FileManager.default.createSymbolicLink(at: clip, withDestinationURL: sibling)
        XCTAssertThrowsError(try files.first?.validate())
    }

    func testAnUnresponsiveHeaderReadCannotBlockThePage() async throws {
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let timedOut = await WebAlphaSource.scan(in: project, timeout: .milliseconds(15)) { _ in
            // A file read may ignore cancellation and produce results late.
            await Task.detached { try? await Task.sleep(for: .milliseconds(250)) }.value
            return [source]
        }
        XCTAssertTrue(timedOut.isEmpty)
        let retry = await WebAlphaSource.scan(in: project)
        XCTAssertEqual(retry.map(\.url), [clip])
    }

    func testAlphaIsPairedWithEachColourSample() async throws {
        let file = try XCTUnwrap(clip)
        try await WebMFixture.read { try Self.checkAlphaSamples(in: file) }
    }

    private static func checkAlphaSamples(in clip: URL) throws {
        let color = try WebMFile.open(at: clip)
        let mask = try color.alphaVideo()
        XCTAssertEqual(color.frameCount, 3)
        XCTAssertEqual(mask.frameCount, color.frameCount)
        let a = color.makeVideoReader(), b = mask.makeVideoReader()
        while let next = a.copyNextSampleBuffer() {
            let plane = try XCTUnwrap(b.copyNextSampleBuffer())
            XCTAssertEqual(next.presentationTimeStamp, plane.presentationTimeStamp)
            XCTAssertEqual(next.duration, plane.duration)
        }
        XCTAssertTrue(b.atEnd)
        let opaque = try WebMFile.open(with: WebMFixture.vp9)
        XCTAssertThrowsError(try opaque.alphaVideo())
    }

    /// Exercises only off-line decoders. No player, screen or output device.
    func testConvertingKeepsTransparentHalfAndOpaqueBandsAndTiming() async throws {
        try await checkBands()
    }

    func testFullRangeColourDoesNotCompressTheCoverageToVideoRange() async throws {
        var data = try Data(contentsOf: clip)
        // Set the Matroska Colour/Range element to full range.
        let range = try XCTUnwrap(data.range(of: Data([0x55, 0xb9, 0x81, 0x01])))
        data[range.upperBound - 1] = 2
        try data.write(to: clip)
        try await checkBands()
    }

    func testAnUnlabelledColourSpaceKeepsTheVP9MasksOwnRange() async throws {
        var data = try Data(contentsOf: clip)
        // Replace the Colour element with an equal-sized Void. Only the
        // alpha key frame now specifies its range, with colour space zero.
        let colour = try XCTUnwrap(data.range(of: Data([0x55, 0xb0, 0x84, 0x55, 0xb9, 0x81, 0x01])))
        data.replaceSubrange(colour, with: [0xec, 0x85, 0, 0, 0, 0, 0])
        let key = try XCTUnwrap(data.range(of: Data([0xa5, 0xb0, 0x82, 0x49, 0x83, 0x42, 0])))
        data[key.upperBound - 1] = 0x10
        try data.write(to: clip)
        try await checkBands()
    }

    private func checkBands() async throws {
        guard try await WebMFixture.supportsVP9() else { throw XCTSkip("VP9 decoding unavailable") }
        let movie = root.appendingPathComponent("sample.mov")
        try await WebVP9AlphaMovie.write(from: clip, to: movie)
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.002)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        let reader = try AVAssetReader(asset: asset)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            let pixel = try XCTUnwrap(sample.imageBuffer)
            XCTAssertEqual(CVPixelBufferGetWidth(pixel), 96)
            XCTAssertEqual(CVPixelBufferGetHeight(pixel), 64)
            guard CVPixelBufferLockBaseAddress(pixel, .readOnly) == 0 else { return XCTFail("pixel access") }
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let plane = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
            let row = plane.advanced(by: CVPixelBufferGetBytesPerRow(pixel) * 32)
            let alpha = [16, 48, 80].map { Int(row[4 * $0 + 3]) }
            XCTAssertLessThanOrEqual(alpha[0], 4)
            XCTAssertLessThanOrEqual(abs(alpha[1] - 128), 4)
            XCTAssertGreaterThanOrEqual(alpha[2], 250)
            count += 1
        }
        XCTAssertEqual(count, 3)
    }

    func testConversionFinishesBothTracksWhenTheInputAlsoHasOpus() async throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.bandsWithSound, options: .ignoreUnknownCharacters))
        try await checkTrackDurations(data, expected: 2)
    }

    func testAudioBeforeTheFirstPictureDoesNotShortenTheEndOfTheMovie() async throws {
        var data = try XCTUnwrap(Data(base64Encoded: Self.bandsWithSound, options: .ignoreUnknownCharacters))
        // Delay the first two video blocks to 113 and 140 ms. The third
        // still starts at 167 ms, and the audio runs from 0 to 2 seconds.
        for (header, time) in [([0xa1, 0xae, 0x81, 0, 0, 0] as [UInt8], 113), ([0xa1, 0x93, 0x81, 0, 83, 0], 140)] {
            let block = try XCTUnwrap(data.range(of: Data(header)))
            data[block.lowerBound + 4] = UInt8(time)
        }
        try await checkTrackDurations(data, expected: 1.887)
    }

    func testSoundStartingAfterTheLastPictureLeavesASilentOverlay() async throws {
        try await checkNonOverlappingTracks(delaying: 0x82)
    }

    func testSoundEndingBeforeTheFirstPictureLeavesASilentOverlay() async throws {
        try await checkNonOverlappingTracks(delaying: 0x81)
    }

    private func checkNonOverlappingTracks(delaying track: UInt8) async throws {
        guard try await WebMFixture.supportsVP9() else { throw XCTSkip("VP9 decoding unavailable") }
        var data = try XCTUnwrap(Data(base64Encoded: Self.bandsWithSound, options: .ignoreUnknownCharacters))
        // All Block and SimpleBlock headers in this fixture have one-byte
        // sizes and track IDs. Shift one track by 10 × 256 milliseconds.
        let blockIDs: Set<UInt8> = [0xa1, 0xa3]
        var shifted = 0
        for i in 0..<(data.count - 5) where blockIDs.contains(data[i]) {
            guard data[i + 2] == track else { continue }
            data[i + 3] += 10
            shifted += 1
        }
        XCTAssertEqual(shifted, track == 0x81 ? 24 : 34)
        try data.write(to: clip)
        let movie = root.appendingPathComponent("silent.mov")
        try await WebVP9AlphaMovie.write(from: clip, to: movie)
        let asset = AVURLAsset(url: movie)
        let video = try await asset.loadTracks(withMediaType: .video)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertTrue(sound.isEmpty)
    }

    private func checkTrackDurations(_ data: Data, expected: Double) async throws {
        guard try await WebMFixture.supportsVP9() else { throw XCTSkip("VP9 decoding unavailable") }
        try data.write(to: clip, options: .atomic)
        let movie = root.appendingPathComponent("overlay.mov")
        try await WebVP9AlphaMovie.write(from: clip, to: movie)
        let asset = AVURLAsset(url: movie)
        for kind: AVMediaType in [.audio, .video] {
            let tracks = try await asset.loadTracks(withMediaType: kind)
            let span = try await XCTUnwrap(tracks.first).load(.timeRange)
            XCTAssertEqual(span.duration.seconds, expected, accuracy: 0.025)
        }
        XCTAssertEqual(try Data(contentsOf: clip), data)
    }

    func testWebKitByteRangesAreBounded() {
        func span(_ value: String?) -> Range<Int>? { WebAlphaMovieHandler.range(value, length: 24) }
        XCTAssertEqual(span(nil), 0..<24)
        XCTAssertEqual(span("bytes=0-1"), 0..<2)
        XCTAssertEqual(span("bytes=-2"), 22..<24)
        XCTAssertEqual(span("bytes=11-"), 11..<24)
        XCTAssertEqual(span("bytes=23-\(Int.max)"), 23..<24)
        for header in ["", "bytes=", "bytes=-", "bytes=-0", "bytes=1-0", "bytes=24-", "bytes=10-11,14-15", "bytes=--2"] {
            XCTAssertNil(span(header), header)
        }
    }

    private actor Count {
        var value = 0
        func add() { value += 1 }
    }

    func testConcurrentRequestsShareACopyAndReplacementsInvalidateIt() async throws {
        let calls = Count()
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            await calls.add()
            try await Task.sleep(for: .milliseconds(30))
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        async let a = cache.movie(for: source)
        async let b = cache.movie(for: source)
        let (first, second) = try await (a, b)
        XCTAssertTrue(first === second)
        let cached = try await cache.movie(for: source)
        let bytes = try await cached.read(0..<4)
        XCTAssertEqual(bytes, Data([0x1A, 0x45, 0xDF, 0xA3]))
        let total = await calls.value
        XCTAssertEqual(total, 1)
        try WebMFixture.vp9.write(to: clip, options: .atomic)
        do {
            _ = try await cache.movie(for: source)
            XCTFail("the stale copy was reused")
        } catch {}
        let cleared = await cache.removeUnused()
        XCTAssertEqual(cleared, 0, "an active reader holds the cached file")
        let stillReadable = try await first.read(0..<4)
        XCTAssertEqual(stillReadable, bytes)
    }

    func testCleanupDoesNotRemoveAnActiveCopyOrCrossItsBudget() async throws {
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let copy = project.appendingPathComponent("other.webm")
        try FileManager.default.copyItem(at: clip, to: copy)
        let files = WebAlphaSource.discover(in: project)
        XCTAssertEqual(files.count, 2)
        let first = try XCTUnwrap(files.first)
        let second = try XCTUnwrap(files.last)
        let cache = WebAlphaMovieCache(directory: cacheDir, budget: first.stamp.size, capacity: { _ in .max }) { source, output, _ in
            try FileManager.default.copyItem(at: source, to: output)
        }
        let live = try await cache.movie(for: first)
        do {
            _ = try await cache.movie(for: second)
            XCTFail("the cache must stay bounded while the first copy is held")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteOutOfSpace)
        }
        let spare = cacheDir.appendingPathComponent("spare.mov")
        try Data([1, 2, 3]).write(to: spare)
        let released = await cache.removeUnused()
        XCTAssertEqual(released, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spare.path))
        let retained = try await cache.movie(for: first)
        XCTAssertTrue(live === retained)
    }

    func testQueuedJobCanEvictItsPredecessorAfterThePlayerReleasesIt() async throws {
        let first = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        try FileManager.default.copyItem(at: clip, to: project.appendingPathComponent("other.webm"))
        let second = try XCTUnwrap(WebAlphaSource.discover(in: project).first { $0.url != first.url })
        let (a, releaseA) = AsyncStream<Void>.makeStream()
        let (b, releaseB) = AsyncStream<Void>.makeStream()
        let entered = Count()
        defer { releaseA.finish(); releaseB.finish() }
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), budget: first.stamp.size,
                                       capacity: { _ in .max }) { source, output, _ in
            let firstSource = source == first.url
            if firstSource { await entered.add() }
            var gate = (firstSource ? a : b).makeAsyncIterator()
            _ = await gate.next()
            try FileManager.default.copyItem(at: source, to: output)
        }
        let firstPlayer = Task { _ = try await cache.movie(for: first) }
        try await waitForCache { await entered.value == 1 }
        let nextPlayer = Task { try await cache.movie(for: second) }
        try await waitForCache { await cache.pendingConversionCount == 2 }
        releaseA.finish()
        try await firstPlayer.value
        releaseB.finish()
        let movie = try await nextPlayer.value
        XCTAssertEqual(movie.length, second.stamp.size)
    }

    func testAnUnresponsiveInputCanTimeOutWithoutHoldingTheNextMovie() async throws {
        let stalled = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        try FileManager.default.copyItem(at: clip, to: project.appendingPathComponent("ready.webm"))
        let ready = try XCTUnwrap(WebAlphaSource.discover(in: project).first { $0.url != stalled.url })
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let directory = root.appendingPathComponent("cache")
        let cache = WebAlphaMovieCache(directory: directory, capacity: { _ in .max }) {
            source, output, _ in
            if source == stalled.url {
                try await WebAlphaMovieDeadline.read(within: .milliseconds(50)) {
                    _ = gate.wait(timeout: .now() + 5)
                }
            }
            try FileManager.default.copyItem(at: source, to: output)
        }
        do {
            _ = try await cache.movie(for: stalled)
            XCTFail("the input never became readable")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        let movie = try await cache.movie(for: ready)
        XCTAssertEqual(movie.length, ready.stamp.size)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [ready.key + ".mov"])
    }

    private func waitForCache(_ ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testMovieIsProtectedBetweenRangesUntilAllPlayersReleaseIt() async throws {
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let handler = WebAlphaMovieHandler(cache: cache)
        handler.configure([source])
        let first = await handler.handle(["prepare", source.token, "1"])
        let second = await handler.handle(["prepare", source.token, "2"])
        XCTAssertTrue(first && second)
        let during = await cache.removeUnused()
        XCTAssertEqual(during, 0)
        _ = await handler.handle(["release", source.token, "1"])
        let playing = await cache.removeUnused()
        XCTAssertEqual(playing, 0)
        _ = await handler.handle(["release", source.token, "2"])
        let done = await cache.removeUnused()
        XCTAssertEqual(done, Int64(source.stamp.size))
        handler.reset()
        let previous = await handler.handle(["prepare", source.token, "3"])
        XCTAssertFalse(previous)
    }

    @MainActor
    func testReloadReleasesOldPlayersAndKeepsDocumentRoutes() async throws {
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let handler = WebAlphaMovieHandler(cache: cache)
        handler.configure([source])
        let first = await handler.handle(["prepare", source.token, "a-1"])
        XCTAssertTrue(first)
        handler.endDocument()
        let released = await cache.removeUnused()
        XCTAssertEqual(released, Int64(source.stamp.size))
        let second = await handler.handle(["prepare", source.token, "b-1"])
        XCTAssertTrue(second)
        _ = await handler.handle(["release", source.token, "a-1"])
        let live = await cache.removeUnused()
        XCTAssertEqual(live, 0)
        handler.reset()
    }

    private actor Work {
        enum Phase { case idle, working, stopping, finished }
        var phase = Phase.idle
        var overlapped = false
        func encode() async throws {
            if phase != .idle {
                overlapped = phase != .finished
                return
            }
            phase = .working
            defer { phase = .finished }
            do { try await Task.sleep(for: .seconds(5)) } catch {
                phase = .stopping
                // A system encoder can finish asynchronously after cancellation.
                await Task.detached { try? await Task.sleep(for: .milliseconds(220)) }.value
                throw error
            }
        }

        func wait(until target: Phase) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while phase != target {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    @MainActor
    func testReloadDiscardsLateRepliesFromThePreviousDocument() async throws {
        let work = Work()
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            try await work.encode()
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let handler = WebAlphaMovieHandler(cache: cache)
        handler.configure([source])
        let first = Task { await handler.handle(["prepare", source.token, "1"]) }
        try await work.wait(until: .working)
        handler.endDocument()
        try await work.wait(until: .stopping)
        let retry = await handler.handle(["prepare", source.token, "1"])
        let late = await first.value
        XCTAssertFalse(late)
        XCTAssertTrue(retry)
        handler.reset()
    }

    @MainActor
    func testConversionMakingProgressSurvivesTheIdleDeadlineAndIsReused() async throws {
        let count = Count()
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) {
            source, output, progress in
            await count.add()
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(40))
                progress()
            }
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let handler = WebAlphaMovieHandler(cache: cache, preparationTimeout: .milliseconds(250))
        handler.configure([source])
        let ready = await handler.handle(["prepare", source.token, "a"])
        XCTAssertTrue(ready)
        handler.endDocument()
        let again = await handler.handle(["prepare", source.token, "b"])
        XCTAssertTrue(again)
        let runs = await count.value
        XCTAssertEqual(runs, 1)
        handler.reset()
    }

    @MainActor
    func testAQueuedPlayerCanFallBackWhileAnUnrelatedEncoderIsStalled() async throws {
        let work = Work()
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            try await work.encode()
            try FileManager.default.copyItem(at: source, to: output)
        }
        let first = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let other = project.appendingPathComponent("queued.webm")
        try FileManager.default.copyItem(at: clip, to: other)
        let second = try XCTUnwrap(WebAlphaSource.discover(in: project).first { $0.url != first.url })
        let blocker = Task { try await cache.movie(for: first) }
        defer { blocker.cancel() }
        try await work.wait(until: .working)
        let handler = WebAlphaMovieHandler(cache: cache, preparationTimeout: .milliseconds(50))
        handler.configure([second])
        let admitted = await handler.handle(["prepare", second.token, "a"])
        XCTAssertFalse(admitted)
        let phase = await work.phase
        XCTAssertEqual(phase, .working)
        blocker.cancel()
        _ = await blocker.result
        _ = try await cache.movie(for: second)
        let overlap = await work.overlapped
        XCTAssertFalse(overlap)
    }

    func testCancellationKeepsTheEncoderSlotUntilTheWorkerFinishes() async throws {
        let work = Work()
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in .max }) { source, output, _ in
            try await work.encode()
            try FileManager.default.copyItem(at: source, to: output)
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let first = Task { try await cache.movie(for: source) }
        try await work.wait(until: .working)
        first.cancel()
        try await work.wait(until: .stopping)
        _ = try await cache.movie(for: source)
        _ = await first.result
        let overlap = await work.overlapped
        XCTAssertFalse(overlap)
    }

    func testAbandonedPartialsAreCleanedButALiveConversionIsKept() async throws {
        let folder = root.appendingPathComponent("cache", isDirectory: true)
        let work = Work()
        let cache = WebAlphaMovieCache(directory: folder, capacity: { _ in .max }) { source, output, _ in
            try FileManager.default.copyItem(at: source, to: output)
            try await work.encode()
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        let active = Task { try await cache.movie(for: source) }
        try await work.wait(until: .working)
        let abandoned = folder.appendingPathComponent(UUID().uuidString + ".partial.mov")
        try Data([1,2,3]).write(to: abandoned)
        let released = await cache.removeUnused()
        XCTAssertEqual(released, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        active.cancel()
        _ = await active.result
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAnInvisibleBlockSuppliesReferencesWithoutAPresentedFrame() async throws {
        guard try await WebMFixture.supportsVP9() else { throw XCTSkip("VP9 decoding unavailable") }
        var bytes = try Data(contentsOf: clip)
        // The second Block in the three-frame fixture, at 167 ms. Set
        // its invisible bit, leaving the following inter frame in place.
        let block = try XCTUnwrap(bytes.range(of: Data([0xa1, 0x93, 0x81, 0, 0xa7, 0, 0x86])))
        bytes[block.lowerBound + 5] |= 0x08
        try bytes.write(to: clip)
        let movie = root.appendingPathComponent("invisible.mov")
        try await WebVP9AlphaMovie.write(from: clip, to: movie)
        let asset = AVURLAsset(url: movie)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        let reader = try AVAssetReader(asset: asset)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        while let frame = output.copyNextSampleBuffer() {
            if frame.imageBuffer != nil { times.append(frame.presentationTimeStamp.seconds) }
        }
        XCTAssertEqual(times.count, 2)
        XCTAssertEqual(try XCTUnwrap(times.last), 0.333, accuracy: 0.002)
    }

    func testAStalledFinalizationTimesOutAndLateRepliesAreHarmless() async throws {
        var late: (@Sendable () -> Void)?
        do {
            try await WebVP9AlphaMovie.finish(timeout: .milliseconds(25)) { late = $0 }
            XCTFail("timed out writer reported success")
        } catch WebVP9AlphaMovie.Failure.timeout {}
        late?()
        try await WebVP9AlphaMovie.finish { $0() }
    }

    func testCancellationInterruptsAStalledFinalization() async {
        let job = Task {
            try await WebVP9AlphaMovie.finish { _ in }
        }
        job.cancel()
        do {
            try await job.value
            XCTFail("cancelled writer reported success")
        } catch is CancellationError {} catch {
            XCTFail("unexpected result: \(error)")
        }
    }

    func testAnOutOfSpaceVolumeNeverStartsAConversion() async throws {
        let cache = WebAlphaMovieCache(directory: root.appendingPathComponent("cache"), capacity: { _ in 0 }) { _, _, _ in
            XCTFail("no space to prepare the movie")
        }
        let source = try XCTUnwrap(WebAlphaSource.discover(in: project).first)
        do {
            _ = try await cache.movie(for: source)
            XCTFail("started without room for the copy")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteOutOfSpace)
        }
    }

    // Two seconds of the three alpha bands at 96×64, 12 fps, generated
    // with libvpx-vp9 and a 48 kHz stereo silent Opus track.
    private static let bandsWithSound = """
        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
        """
}
