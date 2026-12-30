import XCTest

@testable import WallpaperMachine

/// What a library wallpaper must have before any display changes to it. A scene's entry is
/// checked where it lives; the shared resources it also needs are read from wherever this Mac
/// has them installed, so the scenes that pass here stand them in under a home of their own.
@MainActor
final class WallpaperPlaybackPreflightTests: XCTestCase {
    private var library: URL!

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-preflight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: library)
    }

    func testAVideoWithoutAPlayableFileAndAPageWithoutItsEntryAreRefused() async throws {
        try write(["type": "Video", "file": "clip.mp4"])
        await assertFailure(.undecodableVideo)
        try Data().write(to: library.appendingPathComponent("item/clip.mp4"))
        await assertFailure(.undecodableVideo, "an empty file is not a video")

        try write(["type": "web", "file": "index.html"])
        await assertFailure(.missingWebEntry)
        try write(["type": "web"])
        await assertFailure(.missingWebEntry, "a page names its entry")
    }

    func testAPlayableVideoAPresentPageAndOtherKindsPass() async throws {
        try write(["type": "video", "file": "clip.mp4"])
        try Data(repeating: 1, count: 64).write(to: library.appendingPathComponent("item/clip.mp4"))
        try await check()

        try write(["type": "web", "file": "index.html"])
        try Data("<html></html>".utf8).write(to: library.appendingPathComponent("item/index.html"))
        try await check()

        try write(["type": "application", "file": "app.exe"])
        try await check()
        try write([:])
        try await check()
    }

    func testEntryMustBeANonemptyRegularFileInsideTheProject() async throws {
        let external = library.appendingPathComponent("external")
        try Data([1]).write(to: external)
        try write(["type": "web", "file": "folder"])
        let folder = library.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: external)
        try Data().write(to: folder.appendingPathComponent("empty"))
        try Data([1]).write(to: folder.appendingPathComponent("present"))
        for entry in ["folder", "empty", "../external", "link", "/present", "present\0ignored"] {
            try write(["type": "web", "file": entry])
            await assertFailure(.missingWebEntry, entry)
            try write(["type": "video", "file": entry])
            await assertFailure(.undecodableVideo, entry)
        }
        try write(["type": "scene", "file": "custom"])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("custom.pkg"), withDestinationURL: external)
        await assertFailure(.missingSceneEntry)
    }

    func testRedirectedManifestAndUnsafeProjectIDsAreRefusedBeforeInspection() async throws {
        try write(["type": "web", "file": "index.html"])
        let manifest = library.appendingPathComponent("item/project.json")
        let outside = library.appendingPathComponent("project.json")
        try Data("{}".utf8).write(to: outside)
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: outside)
        await assertThrows("the manifest must be a regular file in this project")
        do {
            try await WallpaperPlaybackPreflight.check(wallpaperID: "item/..", library: library) { _ in .supported }
            XCTFail("the library itself is not an installed wallpaper")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadInvalidFileName)
        }
    }

    func testASceneWithoutAPackageOrSceneFileIsRefusedBeforeItsResourcesAreRead() async throws {
        try write(["type": "scene", "file": "app_wallpaper.exe"])
        try Data("MZ".utf8).write(to: library.appendingPathComponent("item/app_wallpaper.exe"))
        await assertFailure(.missingSceneEntry)
    }

    /// An entry called `project` resolves to `project.json`, and the file of that name in the folder
    /// is the manifest itself, which holds no scene.
    func testAScenesOwnManifestIsNotItsSceneFile() async throws {
        try write(["type": "scene", "file": "project.exe"])
        try Data("MZ".utf8).write(to: library.appendingPathComponent("item/project.exe"))
        await assertFailure(.missingSceneEntry)
    }

    /// The other side of that refusal: a scene that brings its package or its scene file, under the
    /// name the renderer resolves from its manifest, is never held back for its entry.
    func testASceneThatBringsItsPackageOrSceneFilePasses() async throws {
        let resources = try installSharedResources()
        let scenes: [(manifest: [String: String], file: String)] = [
            (["type": "scene", "file": "scene.json"], "scene.pkg"),
            (["type": "scene", "file": "scene.json"], "scene.json"),
            (["type": "scene"], "scene.pkg"),
            (["type": "Scene", "file": "main"], "main.json"),
            (["type": "scene", "file": "custom.json"], "custom.pkg"),
            (["type": "scene", "file": "scene.v1 final"], "scene.pkg"),
            (["type": "scene", "file": "project.exe"], "project.pkg"),
            (["type": "scene", "file": "sub/project.exe"], "sub/project.json"),
        ]
        for scene in scenes {
            let folder = library.appendingPathComponent("item", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try write(scene.manifest)
            let file = folder.appendingPathComponent(scene.file)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("content".utf8).write(to: file)
            do { try await check() } catch {
                XCTFail("\(scene.manifest) holding \(scene.file) was refused: \(error)")
            }
        }
        XCTAssertEqual(getenv("WALLPAPER_MACHINE_ASSETS_ROOT").map { String(cString: $0) }, resources.path,
                       "the renderer is pointed at the resources the scene was checked against")
    }

    func testAVideoFormatNothingPlaysIsARefusalThatNamesIt() async throws {
        try write(["type": "video", "file": "clip.mp4"])
        try Data(repeating: 1, count: 64).write(to: library.appendingPathComponent("item/clip.mp4"))
        do {
            try await check { _ in .unsupported(.init(container: "MP4", codec: "AV1"), .needsHardwareAV1Decode) }
            XCTFail("an AV1 clip without hardware decode passed")
        } catch let error as WallpaperActionError {
            XCTAssertTrue(error.localizedDescription.contains("AV1"), error.localizedDescription)
        }
    }

    func testAMissingOversizedOrUnreadableManifestFails() async throws {
        await assertThrows("no project.json")
        let folder = library.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appendingPathComponent("project.json"))
        await assertThrows("not JSON")
        try Data(count: WallpaperPlaybackPreflight.manifestByteLimit + 1)
            .write(to: folder.appendingPathComponent("project.json"))
        do {
            try await check()
            XCTFail("an oversized manifest was read")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadTooLarge)
        }
    }

    func testImplicitEntryDoesNotOverrideAnInvalidExplicitPath() async throws {
        try write(["type": "scene"])
        try Data([1]).write(to: library.appendingPathComponent("item/scene.pkg"))
        for entry in ["", "../scene.json", "/scene.json", "scene\0.json"] {
            try write(["type": "scene", "file": entry])
            await assertFailure(.missingSceneEntry, entry)
        }
    }

    func testBlockedManifestDoesNotHoldMainActorOrAllowUnlimitedRetries() async throws {
        let entered = AsyncGate()
        let release = DispatchSemaphore(value: 0)
        let sleeper = ManualSleeper()
        let probes = WallpaperPlaybackPreflight.Probes(sleep: sleeper.closure) { folder in
            XCTAssertFalse(Thread.isMainThread)
            if folder.lastPathComponent == "item" {
                entered.open()
                release.wait()
            }
            return try .init(data: Data("{}".utf8))
        }
        let library = try XCTUnwrap(library)
        let blocked = Task {
            try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, probes: probes) { _ in .supported }
        }
        defer { release.signal() }
        await entered.wait()
        await sleeper.waitUntilPending()
        XCTAssertTrue(sleeper.fireNext())
        do { try await blocked.value; XCTFail("a timed out read was accepted") }
        catch { XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, .timedOut) }
        for _ in 0..<3 {
            do {
                try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, probes: probes) { _ in .supported }
                XCTFail("an overlapping read was started")
            } catch { XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, .timedOut) }
        }
        XCTAssertEqual(probes.outstanding.count, 1)
        try await WallpaperPlaybackPreflight.check(wallpaperID: "other", library: library, probes: probes) { _ in .supported }
        XCTAssertEqual(probes.outstanding.count, 1)
    }

    func testTimedOutVideoProbeIsFencedUntilTheReadFinishesAndThenRetried() async throws {
        try write(["type": "video", "file": "clip.mp4"])
        try Data([1]).write(to: library.appendingPathComponent("item/clip.mp4"))
        let library = try XCTUnwrap(library)
        let sleeper = ManualSleeper()
        let gate = AsyncGate()
        let probes = WallpaperPlaybackPreflight.Probes(sleep: sleeper.closure)
        let task = Task {
            try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, probes: probes) { _ in
                await gate.wait()
                return .supported
            }
        }
        defer { gate.open() }
        await gate.waitUntilWaiting()
        await sleeper.waitUntilPending()
        XCTAssertTrue(sleeper.fireNext())
        do { try await task.value; XCTFail("a timed out video was accepted") }
        catch { XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, .timedOut) }
        XCTAssertEqual(probes.outstanding.count, 1)
        gate.open()
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while !probes.outstanding.isEmpty && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(probes.outstanding.isEmpty)
        try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, probes: probes) { _ in
            .unreadable("volume busy")
        }
        XCTAssertEqual(sleeper.pendingCount, 0)
    }

    func testDifferentStuckFilesCannotGrowTheNumberOfOutstandingProbesWithoutBound() async throws {
        let library = try XCTUnwrap(library)
        let gate = AsyncGate()
        let sleeper = ManualSleeper()
        let probes = WallpaperPlaybackPreflight.Probes(sleep: sleeper.closure)
        defer { gate.open() }
        for n in 1...WallpaperPlaybackPreflight.Probes.maximumOutstanding {
            let folder = library.appendingPathComponent(String(n), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"type":"video","file":"clip.mp4"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try Data([1]).write(to: folder.appendingPathComponent("clip.mp4"))
            let task = Task {
                try await WallpaperPlaybackPreflight.check(wallpaperID: String(n), library: library, probes: probes) { _ in
                    await gate.wait()
                    return .supported
                }
            }
            await gate.waitUntilWaiting(n)
            await sleeper.waitUntilPending()
            sleeper.fireNext()
            do { try await task.value; XCTFail("a blocked file should time out") }
            catch { XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, .timedOut) }
        }
        do {
            try await WallpaperPlaybackPreflight.check(wallpaperID: "further", library: library, probes: probes) { _ in .supported }
            XCTFail("the saturated pool must refuse more work")
        } catch { XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, .timedOut) }
        XCTAssertEqual(probes.outstanding.count, WallpaperPlaybackPreflight.Probes.maximumOutstanding)
        gate.open()
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while !probes.outstanding.isEmpty && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(probes.outstanding.isEmpty)
    }

    func testCancellingAFormatCheckReleasesTheCallerBeforeTheFileResponds() async throws {
        try write(["type": "video", "file": "clip.mp4"])
        try Data([1]).write(to: library.appendingPathComponent("item/clip.mp4"))
        let library = try XCTUnwrap(library)
        let gate = AsyncGate()
        let probes = WallpaperPlaybackPreflight.Probes()
        let task = Task {
            try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, probes: probes) { _ in
                await gate.wait()
                return .supported
            }
        }
        defer { gate.open() }
        await gate.waitUntilWaiting()
        task.cancel()
        do { try await task.value; XCTFail("a cancelled video was accepted") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(gate.waitingCount, 1)
    }

    // MARK: - helpers

    /// Stands in for the shared scene resources under a home and preferences of this test's own,
    /// and puts the environment back afterwards: a scene that passes exports the folder it was
    /// checked against to the renderer.
    private func installSharedResources() throws -> URL {
        let suite = try TemporaryDefaults.make(for: self).suite
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-preflight-home-\(UUID().uuidString)", isDirectory: true)
        let names = ["WALLPAPER_MACHINE_HOME", "WALLPAPER_MACHINE_ASSETS_ROOT", ClientPreferences.suiteEnvironmentKey]
        let saved = names.map { name in (name, getenv(name).map { String(cString: $0) }) }
        addTeardownBlock {
            for (name, value) in saved {
                if let value { setenv(name, value, 1) } else { unsetenv(name) }
            }
            try? FileManager.default.removeItem(at: home)
        }
        setenv("WALLPAPER_MACHINE_HOME", home.path, 1)
        setenv(ClientPreferences.suiteEnvironmentKey, suite, 1)
        let resources = ClientPaths.managedAssetsURL
        for marker in ["shaders/genericimage2.vert", "shaders/genericimage2.frag",
                       "materials/util/effectpassthrough.json"] {
            let file = resources.appendingPathComponent(marker)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
        }
        return resources
    }

    private func write(_ manifest: [String: String]) throws {
        let folder = library.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("project.json"))
    }

    private func check(
        videoFormat: @escaping @Sendable (URL) async -> VideoFormatSupport.Verdict = { _ in .unreadable("not inspected") }
    ) async throws {
        try await WallpaperPlaybackPreflight.check(wallpaperID: "item", library: library, videoFormat: videoFormat)
    }

    private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await check()
            XCTFail("passed: \(message)", file: file, line: line)
        } catch {}
    }

    private func assertFailure(_ expected: WallpaperPlaybackPreflight.Failure, _ message: String = "",
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await check()
            XCTFail("passed: \(message)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? WallpaperPlaybackPreflight.Failure, expected, message, file: file, line: line)
        }
    }
}
