import Darwin
import XCTest

@testable import WallpaperMachine

/// Moving the library and the downloads to another folder (an external drive) and back: the copy
/// made while the app runs, the switch at the next launch, and every way that must leave the
/// library where it was.
final class StorageMoveServiceTests: XCTestCase {
    private var root: URL!
    private var support: URL { root.appendingPathComponent("support", isDirectory: true) }
    /// The folder the user picks, standing in for an external drive.
    private var drive: URL { root.appendingPathComponent("Drive", isDirectory: true) }
    private var target: URL { drive.appendingPathComponent(StorageLocation.folderName, isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("storage-move-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try put("project-101", "Library/101/project.json")
        try put("movie-102", "Library/102/movie.mp4")
        try put("partial", "Downloads/Workshop/123/steamapps/part.bin")
        try put("[]", "Downloads/workshop-requests.json")
        try put("settings", "config.toml")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // MARK: Moving

    func testCopiedMovePreservesOnlyVerifiedDownloadReceiptsForItsOwnDirectories() throws {
        let original = support.appendingPathComponent("Library")
        let project = #"{"type":"video","file":"movie.mp4"}"#
        for id in ["101", "102", "103", "104", "105"] {
            try put(project, "Library/\(id)/project.json")
            try put("movie", "Library/\(id)/movie.mp4")
            if id == "102" { continue }  // Local project with a numeric folder name.
            try WorkshopOrigin.markDownload(id, in: original.appendingPathComponent(id))
            guard WorkshopOrigin.matches(id, in: original) else {
                throw XCTSkip("The temporary volume cannot retain a download receipt.")
            }
        }
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        let staging = target.appendingPathComponent(StorageMoveService.stagingName)
        XCTAssertFalse(WorkshopOrigin.matches("101", in: staging.appendingPathComponent("Library")))

        // Identical names and manifests do not justify transferring the receipt to a
        // source replacement, a substituted staging directory, or a changed project.
        try FileManager.default.moveItem(at: original.appendingPathComponent("103"), to: root.appendingPathComponent("old103"))
        try put(project, "Library/103/project.json")
        try FileManager.default.moveItem(at: staging.appendingPathComponent("Library/104"), to: root.appendingPathComponent("old104"))
        try put(project, "Library/104/project.json", in: staging)
        try put(#"{"type":"video","title":"Replacement","file":"movie.mp4"}"#, "Library/105/project.json")
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        let moved = target.appendingPathComponent("Library")
        XCTAssertTrue(WorkshopOrigin.matches("101", in: moved))
        for id in ["102", "103", "104", "105"] {
            XCTAssertFalse(WorkshopOrigin.matches(id, in: moved), id)
        }
    }

    func testMovedReceiptRequiresMatchingManifestBytesEvenWhenSizesAgree() throws {
        let original = support.appendingPathComponent("Library")
        let copy = root.appendingPathComponent("other/Library")
        try put(#"{"type":"video","file":"a.mp4"}"#, "Library/101/project.json")
        try put(#"{"type":"video","file":"b.mp4"}"#, "101/project.json", in: copy)
        try WorkshopOrigin.markDownload("101", in: original.appendingPathComponent("101"))
        guard WorkshopOrigin.matches("101", in: original) else {
            throw XCTSkip("The temporary volume cannot retain a download receipt.")
        }
        let proof = LinkedFolderStore.CopiedDirectory(
            source: try XCTUnwrap(LinkedFolderDestinationIdentity.read(original.appendingPathComponent("101"))),
            destination: try XCTUnwrap(LinkedFolderDestinationIdentity.read(copy.appendingPathComponent("101"))))
        WorkshopOrigin.preserveOnMove("101", from: original, to: copy, copy: proof)
        XCTAssertFalse(WorkshopOrigin.matches("101", in: copy))
    }

    func testCopiedMoveFinishesAtLaunchWithWhatChangedSinceTheCopy() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        let plan = try service.plan(moveTo: drive)
        XCTAssertTrue(plan.copies)
        XCTAssertEqual(plan.targetRoot, target)
        try service.prepare(plan)

        // Nothing the app uses changes until the next launch.
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertNotNil(service.pending)

        // The app keeps running meanwhile: a download arrives, a wallpaper is deleted, one updated.
        try put("new", "Library/103/project.json")
        try FileManager.default.removeItem(at: support.appendingPathComponent("Library/102"))
        try put("project-101 updated", "Library/101/project.json")

        let result = try XCTUnwrap(StorageMoveService.applyPending(support: support))
        XCTAssertNoThrow(try result.get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try read("Library/101/project.json", in: target), "project-101 updated")
        XCTAssertEqual(try read("Library/103/project.json", in: target), "new")
        XCTAssertFalse(exists("Library/102", in: target))
        XCTAssertEqual(try read("Downloads/Workshop/123/steamapps/part.bin", in: target), "partial")
        XCTAssertFalse(exists(StorageMoveService.stagingName, in: target))
        // Settings and the download queue stay; the old copy is out of the way and then deleted.
        XCTAssertEqual(try read("config.toml"), "settings")
        XCTAssertEqual(try read("Downloads/workshop-requests.json"), "[]")
        XCTAssertFalse(exists("Library"))
        XCTAssertFalse(exists("Downloads/Workshop"))
        XCTAssertNil(service.pending)
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: support.path)
            .contains { $0.hasPrefix(StorageMoveService.retiredPrefix) })
    }

    func testMoveOnOneVolumeRenamesWithoutCopyingAndMovesBack() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, sameVolume: true))
        let before = try inode("Library/102/movie.mp4")
        let plan = try service.plan(moveTo: drive)
        XCTAssertFalse(plan.copies)
        try service.prepare(plan)
        XCTAssertFalse(exists(StorageMoveService.stagingName, in: target), "nothing is copied on one volume")

        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try inode("Library/102/movie.mp4", in: target), before, "the same file, renamed")
        XCTAssertFalse(exists("Library"))

        let back = try service.plan(moveTo: nil)
        XCTAssertEqual(back.targetRoot, support)
        try service.prepare(back)
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertEqual(try read("Downloads/Workshop/123/steamapps/part.bin"), "partial")
        XCTAssertFalse(exists("Library", in: target))
    }

    func testCopiedMoveBackToThisMacUsesTheAppSupportFolderAgain() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())

        try service.prepare(try service.plan(moveTo: nil))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertFalse(FileManager.default.fileExists(atPath: StorageLocation.recordURL(support: support).path))
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertFalse(exists("Library", in: target))
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: target.path)
            .contains { $0.hasPrefix(StorageMoveService.retiredPrefix) }, "the copy on the drive is deleted")
    }

    func testCopiedMoveRebindsLiveAndQueuedLinkedWallpapersAndPreservesThemWhileOffline() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.appendingPathComponent("linked").path, mirrorsDeletions: true)
        let old = try linkedReceipts(["101", "102"], in: support)
        link.destinations = old
        link.record.entries = [.init(path: "One", libraryID: "101", stamp: .init(size: 1, modified: 1), owned: true)]
        link.record.pendingRemovals = ["102"]
        try links.save([link])
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        XCTAssertEqual(try links.load(), [link])
        try put("new import", "Library/103/project.json")
        link.destinations?["103"] = try linkedReceipts(["103"], in: support)["103"]
        try links.save([link])
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        let moved = try linkedReceipts(["101", "102", "103"], in: target)
        XCTAssertNotEqual(moved["101"], old["101"])
        XCTAssertNotEqual(moved["102"], old["102"])
        let unplugged = root.appendingPathComponent("disconnected")
        try FileManager.default.moveItem(at: drive, to: unplugged)
        var offline = try XCTUnwrap(links.load().first)
        XCTAssertEqual(offline.destinations, moved)
        XCTAssertEqual(offline.record, link.record)
        offline.path = root.appendingPathComponent("renamed").path
        try links.save([offline])
        try FileManager.default.moveItem(at: unplugged, to: drive)
        XCTAssertEqual(try links.load(), [offline])
        try service.prepare(try service.plan(moveTo: nil))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(try links.load().first?.destinations, try linkedReceipts(["101", "102", "103"], in: support))
    }

    func testFailureAfterPreparingLinkedReceiptsDoesNotSwitchOwnership() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.path)
        link.destinations = try linkedReceipts(["101"], in: support)
        try links.save([link])
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        var reached = false
        let result = try XCTUnwrap(StorageMoveService.applyPending(support: support, beforeCommit: {
            reached = true
            XCTAssertEqual(try links.load(), [link], "The old library is still active before the location commit.")
            throw CocoaError(.fileWriteOutOfSpace)
        }))
        XCTAssertTrue(reached)
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try links.load(), [link])
        XCTAssertEqual(link.destinations, try linkedReceipts(["101"], in: support))
    }

    func testSameVolumeRenameKeepsReceiptsFromAnEarlierCopyWithoutAnInterveningLinkEdit() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.path)
        link.destinations = try linkedReceipts(["101"], in: support)
        try links.save([link])
        let copy = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try copy.prepare(try copy.plan(moveTo: drive))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        let moved = try linkedReceipts(["101"], in: target)
        let rename = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, sameVolume: true))
        try rename.prepare(try rename.plan(moveTo: nil))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(try links.load().first?.destinations, moved)
        XCTAssertEqual(try linkedReceipts(["101"], in: support), moved)
    }

    func testMovesLeaveMalformedLinksForNormalRecovery() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        let malformed = Data("{".utf8)
        try malformed.write(to: links.file)
        let rename = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, sameVolume: true))
        try rename.prepare(try rename.plan(moveTo: drive))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try Data(contentsOf: links.file), malformed)

        let copy = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try copy.prepare(try copy.plan(moveTo: nil))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try links.load(), [])
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("LinkedFolders.unreadable.json")), malformed)
    }

    func testFailedRenameAfterACopiedMoveKeepsPreviousReceipts() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.path)
        link.destinations = try linkedReceipts(["101"], in: support)
        try links.save([link])
        let copy = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try copy.prepare(try copy.plan(moveTo: drive))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        let moved = try linkedReceipts(["101"], in: target)
        let rename = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, sameVolume: true))
        try rename.prepare(try rename.plan(moveTo: nil))
        let result = try XCTUnwrap(StorageMoveService.applyPending(support: support, beforeCommit: {
            XCTAssertEqual(try links.load().first?.destinations, moved)
            throw CocoaError(.fileWriteOutOfSpace)
        }))
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try links.load().first?.destinations, moved)
        XCTAssertEqual(try linkedReceipts(["101"], in: target), moved)
    }

    func testUnreadableLinksBlockARenameWithoutMovingTheLibrary() throws {
        let file = support.appendingPathComponent(LinkedFolderStore.fileName)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let rename = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, sameVolume: true))
        try rename.prepare(try rename.plan(moveTo: drive))
        XCTAssertThrowsError(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.path), [])
    }

    func testANameWhoseCaseChangedAfterPreparationIsNotRemovedAtLaunch() throws {
        try put("owned", "Library/paper/project.json")
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        let intermediate = root.appendingPathComponent("renaming")
        try FileManager.default.moveItem(at: support.appendingPathComponent("Library/paper"), to: intermediate)
        try FileManager.default.moveItem(at: intermediate, to: support.appendingPathComponent("Library/PAPER"))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try read("Library/PAPER/project.json", in: target), "owned")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.appendingPathComponent("Library").path).contains("PAPER"))
    }

    func testMoveDoesNotClaimForeignSourceOrSubstitutedStagingDirectory() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.path)
        link.destinations = try linkedReceipts(["101", "102"], in: support)
        try links.save([link])
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        try FileManager.default.moveItem(at: support.appendingPathComponent("Library/101"), to: root.appendingPathComponent("old101"))
        try put("another installation", "Library/101/project.json")
        let staging = target.appendingPathComponent(StorageMoveService.stagingName)
        try FileManager.default.moveItem(at: staging.appendingPathComponent("Library/102"), to: root.appendingPathComponent("old102"))
        try put("substitution", "Library/102/project.json", in: staging)
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        let receipts = try XCTUnwrap(links.load().first?.destinations)
        let actual = try linkedReceipts(["101", "102"], in: target)
        XCTAssertNotEqual(receipts["101"], actual["101"])
        XCTAssertNotEqual(receipts["102"], actual["102"])
    }

    func testCommittedMoveRecoveryNeverRebindsByName() throws {
        let links = LinkedFolderStore(file: support.appendingPathComponent(LinkedFolderStore.fileName))
        var link = LinkedFolder(path: root.path)
        link.destinations = try linkedReceipts(["101"], in: support)
        try links.save([link])
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        let journal = support.appendingPathComponent(StorageMoveService.pendingFileName)
        let pending = try Data(contentsOf: journal)
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        let copied = try linkedReceipts(["101"], in: target)
        try FileManager.default.moveItem(at: target.appendingPathComponent("Library/101"), to: root.appendingPathComponent("copied"))
        try put("replacement", "Library/101/project.json", in: target)
        try pending.write(to: journal)
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(try links.load().first?.destinations, copied)
        XCTAssertNotEqual(try linkedReceipts(["101"], in: target), copied)
    }

    // MARK: Failures leave the library where it was

    func testLaunchWithoutTheDriveKeepsTheLibraryAndSaysWhy() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        // The drive is unplugged before the next launch.
        try FileManager.default.removeItem(at: drive)

        let result = try XCTUnwrap(StorageMoveService.applyPending(support: support))
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertNil(service.pending, "a failed move is not retried behind the user's back")
        XCTAssertNotNil(service.lastFailure)
        XCTAssertNil(StorageMoveService.applyPending(support: support))
    }

    func testAnotherDriveAtTheSamePathIsNotTakenForTheLibrary() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        try StorageLocation.writeMarker(UUID().uuidString, at: target)

        XCTAssertThrowsError(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/102/movie.mp4"), "movie-102")
    }

    func testMoveRefusesAnUnmarkedStageAndRechecksTheFolderAfterConfirmation() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        let plan = try service.plan(moveTo: drive)
        let stage = target.appendingPathComponent(StorageMoveService.stagingName)
        try put("original", "Library/999/project.json", in: stage)
        XCTAssertThrowsError(try service.prepare(plan))
        XCTAssertThrowsError(try service.plan(moveTo: drive))
        XCTAssertEqual(try read("Library/999/project.json", in: stage), "original")
        XCTAssertNil(service.pending)
    }

    func testMoveNeverMirrorsThroughAReplacedStageOrDownloadsParent() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        let stage = target.appendingPathComponent(StorageMoveService.stagingName)
        let other = root.appendingPathComponent("unrelated")
        try put("personal", "Library/other.txt", in: other)
        try put("personal", "Workshop/other.txt", in: other)
        let container = stage.appendingPathComponent("Downloads")
        for path in [container, stage] {
            try service.prepare(try service.plan(moveTo: drive))
            try FileManager.default.moveItem(at: path, to: root.appendingPathComponent(UUID().uuidString))
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: other)
            XCTAssertThrowsError(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
            XCTAssertEqual(StorageLocation.resolve(support: support), .support)
            XCTAssertEqual(try read("Library/101/project.json"), "project-101")
            XCTAssertEqual(try read("Library/other.txt", in: other), "personal")
            XCTAssertEqual(try read("Workshop/other.txt", in: other), "personal")
            XCTAssertFalse(exists("Library/101", in: other))
            XCTAssertFalse(exists("Workshop/123", in: other))
        }
    }

    func testCancellingAMoveDoesNotDeleteAReplacementAtTheStagingPath() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        let stage = target.appendingPathComponent(StorageMoveService.stagingName)
        try FileManager.default.moveItem(at: stage, to: root.appendingPathComponent("old-stage"))
        try put("personal", "Library/other.txt", in: stage)
        try service.cancelPending()
        XCTAssertNil(service.pending)
        XCTAssertEqual(try read("Library/other.txt", in: stage), "personal")
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
    }

    func testMoveDoesNotCommitOrRollBackAReplacedDestination() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        let result = try XCTUnwrap(StorageMoveService.applyPending(support: support, beforeCommit: {
            try FileManager.default.moveItem(at: self.target.appendingPathComponent("Library"),
                                             to: self.root.appendingPathComponent("published"))
            try self.put("personal", "Library/only.txt", in: self.target)
        }))
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertEqual(try read("Library/only.txt", in: target), "personal")
        XCTAssertFalse(exists(StorageMoveService.stagingName, in: target))
    }

    func testRetiredCleanupSkipsAReplacementButCleansTheOtherOwnedCopy() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        let retired = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(StorageMoveService.retiredPrefix) })
        try FileManager.default.moveItem(at: retired, to: root.appendingPathComponent("retired-original"))
        try put("personal", "Library/only.txt", in: retired)
        try service.prepare(try service.plan(moveTo: nil))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        let owned = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(StorageMoveService.retiredPrefix) })
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(try read("Library/only.txt", in: retired), "personal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
    }

    func testPlanRefusesFoldersThatCannotHoldTheLibrary() throws {
        var volume = FakeVolumes.external
        volume.supportsExclusiveRenaming = false
        XCTAssertThrowsError(try StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, volume: volume)).plan(moveTo: drive))
        volume = FakeVolumes.external
        volume.supportsHardLinks = false
        XCTAssertThrowsError(try StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, volume: volume)).plan(moveTo: drive))
        volume = FakeVolumes.external
        volume.isLocal = false
        XCTAssertThrowsError(try StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, volume: volume)).plan(moveTo: drive))
        volume = FakeVolumes.external
        volume.availableBytes = 10
        XCTAssertThrowsError(try StorageMoveService(support: support, volumes: FakeVolumes(drive: drive, volume: volume)).plan(moveTo: drive))

        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        XCTAssertThrowsError(try service.plan(moveTo: support.appendingPathComponent("Library")), "inside the library")
        XCTAssertThrowsError(try service.plan(moveTo: drive.appendingPathComponent("missing")))
        XCTAssertThrowsError(try service.plan(moveTo: nil), "already on this Mac")
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Something"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try service.plan(moveTo: drive), "a WallpaperMachine folder that is not empty")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.path), [StorageLocation.folderName])
        XCTAssertNil(service.pending)
    }

    func testNoMoveWhileAnInterruptedRestoreIsStillToBePutRight() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        // The backup restore staged afterwards stopped part-way before this launch.
        let transaction = support.appendingPathComponent(WallpaperBackupService.transactionDirectoryName)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: true)

        XCTAssertThrowsError(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "the copy is removed")
        XCTAssertThrowsError(try service.plan(moveTo: drive))
    }

    @MainActor
    func testMoveIsUnblockedAfterRetryingAnInterruptedBackupRollback() throws {
        let transaction = support.appendingPathComponent(WallpaperBackupService.transactionDirectoryName)
        try put("old settings", "old/config.toml", in: transaction)
        let journal = WallpaperBackupJournal(units: [.init(path: "config.toml", existed: true)],
            originalPreferences: [:], absentPreferences: [])
        try JSONEncoder().encode(journal).write(to: transaction.appendingPathComponent("journal.json"))
        let (defaults, domain) = try TemporaryDefaults.make(for: self)
        let backup = WallpaperBackupService(supportRoot: support)
        XCTAssertThrowsError(try backup.applyPendingRestore(defaults: defaults, domainName: domain, recoveryCheckpoint: {
            if $0 == .didRestoreUnit("config.toml") { throw CocoaError(.fileWriteOutOfSpace) }
        }))
        let move = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        XCTAssertThrowsError(try move.plan(moveTo: drive))
        _ = try backup.applyPendingRestore(defaults: defaults, domainName: domain)
        XCTAssertNoThrow(try move.plan(moveTo: drive))
        XCTAssertEqual(try read("config.toml"), "old settings")
    }

    func testOnlyOneMoveWaitsAtATime() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        let plan = try service.plan(moveTo: drive)
        try service.prepare(plan)
        XCTAssertThrowsError(try service.plan(moveTo: drive))
        XCTAssertThrowsError(try service.prepare(plan))
    }

    // MARK: Cancelling

    func testCancellingAWaitingMoveRemovesTheCopyAndTheFolder() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        XCTAssertTrue(exists("\(StorageMoveService.stagingName)/Library/101/project.json", in: target))

        try service.cancelPending()
        XCTAssertNil(service.pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNil(StorageMoveService.applyPending(support: support))
        XCTAssertEqual(StorageLocation.resolve(support: support), .support)
    }

    func testCancellingTheCopyRemovesWhatItCopied() async throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        let plan = try service.plan(moveTo: drive)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try service.prepare(plan)
        }
        do {
            try await task.value
            XCTFail("a cancelled copy must not record a move")
        } catch is CancellationError {}
        XCTAssertNil(service.pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNoThrow(try service.plan(moveTo: drive), "the folder can be chosen again")
    }

    func testCopyThatWasCutShortIsStartedOver() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        // The app quit while copying: a marker and part of a copy, and no move recorded.
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent("\(StorageMoveService.stagingName)/Library/999"), withIntermediateDirectories: true)
        try StorageLocation.writeMarker(UUID().uuidString, at: target)

        try service.prepare(try service.plan(moveTo: drive))
        XCTAssertFalse(exists("\(StorageMoveService.stagingName)/Library/999", in: target))
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
    }

    // MARK: Interrupted launches

    private func interruptAfterStorageSwitch() throws {
        let service = StorageMoveService(support: support, volumes: FakeVolumes(drive: drive))
        try service.prepare(try service.plan(moveTo: drive))
        // A download started after preparation belongs to the final copy too.
        try put("latest", "Downloads/Pixiv/new.bin")
        let journal = support.appendingPathComponent(StorageMoveService.pendingFileName)
        var record: Data?
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support, beforeCommit: {
            record = try Data(contentsOf: journal)
        })).get()

        // Undo retirement with renames, retaining the original directories' identities.
        let retired = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(StorageMoveService.retiredPrefix) })
        for item in StorageLocation.movedItems {
            try FileManager.default.moveItem(at: retired.appendingPathComponent(item), to: support.appendingPathComponent(item))
        }
        StorageMoveService.removeRetiredCopies(support: support)
        try XCTUnwrap(record).write(to: journal)
    }

    func testLaunchThatStoppedAfterTheSwitchFinishesWithoutTouchingTheNewLibrary() throws {
        try interruptAfterStorageSwitch()
        XCTAssertNoThrow(try XCTUnwrap(StorageMoveService.applyPending(support: support)).get())
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
        XCTAssertEqual(try read("Library/101/project.json", in: target), "project-101")
        XCTAssertEqual(try read("Downloads/Pixiv/new.bin", in: target), "latest")
        XCTAssertFalse(exists("Library"))
        XCTAssertFalse(exists("Downloads/Workshop"))
        XCTAssertFalse(exists("Downloads/Pixiv"))
    }

    func testCommittedMoveRetiresOnlyUnchangedSourceDirectories() throws {
        try interruptAfterStorageSwitch()
        try FileManager.default.moveItem(at: support.appendingPathComponent("Library"), to: root.appendingPathComponent("old-library"))
        try put("new installation", "Library/101/project.json")
        try FileManager.default.moveItem(at: support.appendingPathComponent("Downloads/Pixiv"), to: root.appendingPathComponent("old-pixiv"))
        try put("new download", "Downloads/Pixiv/new.bin")

        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(try read("Library/101/project.json"), "new installation")
        XCTAssertEqual(try read("Downloads/Pixiv/new.bin"), "new download")
        XCTAssertFalse(exists("Downloads/Workshop"))
        XCTAssertEqual(try read("Library/101/project.json", in: target), "project-101")
    }

    func testCommittedMoveDoesNotRetireThroughAReplacedDownloadsParent() throws {
        try interruptAfterStorageSwitch()
        let previous = root.appendingPathComponent("previous-downloads")
        try FileManager.default.moveItem(at: support.appendingPathComponent("Downloads"), to: previous)
        try put("unrelated", "Downloads/other.txt")
        try FileManager.default.moveItem(at: previous.appendingPathComponent("Workshop"), to: support.appendingPathComponent("Downloads/Workshop"))

        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(try read("Downloads/Workshop/123/steamapps/part.bin"), "partial")
        XCTAssertEqual(try read("Downloads/other.txt"), "unrelated")
        XCTAssertFalse(exists("Library"))
    }

    func testCommittedMoveWithoutRetirementIdentitiesLeavesTheOldPathsAlone() throws {
        try interruptAfterStorageSwitch()
        var legacy = try XCTUnwrap(StorageMoveService(support: support).pending)
        legacy.retirement = nil
        try JSONEncoder().encode(legacy).write(to: support.appendingPathComponent(StorageMoveService.pendingFileName))
        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertEqual(try read("Downloads/Pixiv/new.bin"), "latest")
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
    }

    func testCommittedMoveKeepsOriginalsWhenPublishedDirectoriesDisappearOrChange() throws {
        try interruptAfterStorageSwitch()
        try FileManager.default.removeItem(at: target.appendingPathComponent("Library"))
        try FileManager.default.moveItem(at: target.appendingPathComponent("Downloads/Pixiv"),
                                         to: root.appendingPathComponent("previous-pixiv"))
        try put("other", "Downloads/Pixiv/new.bin", in: target)

        _ = try XCTUnwrap(StorageMoveService.applyPending(support: support)).get()
        StorageMoveService.removeRetiredCopies(support: support)
        XCTAssertEqual(try read("Library/101/project.json"), "project-101")
        XCTAssertEqual(try read("Downloads/Pixiv/new.bin"), "latest")
        XCTAssertEqual(try read("Downloads/Pixiv/new.bin", in: target), "other")
        XCTAssertFalse(exists("Downloads/Workshop"))
        XCTAssertEqual(StorageLocation.resolve(support: support), .chosen(target))
    }

    // MARK: Helpers

    private func linkedReceipts(_ ids: [String], in storage: URL) throws -> [String: LinkedFolderDestinationIdentity] {
        try Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, try XCTUnwrap(LinkedFolderDestinationIdentity.read(storage.appendingPathComponent("Library").appendingPathComponent(id))))
        })
    }

    private func put(_ text: String, _ path: String, in base: URL? = nil) throws {
        let url = (base ?? support).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in base: URL? = nil) throws -> String {
        try String(contentsOf: (base ?? support).appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String, in base: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (base ?? support).appendingPathComponent(path).path)
    }

    private func inode(_ path: String, in base: URL? = nil) throws -> UInt64 {
        var info = stat()
        guard lstat((base ?? support).appendingPathComponent(path).path, &info) == 0 else { throw POSIXError(.ENOENT) }
        return UInt64(info.st_ino)
    }
}

/// Says the chosen folder is on another disk, of a kind and with room the test picks.
private struct FakeVolumes: StorageVolumeInspecting {
    static let external = StorageVolume(
        identifier: 2, isLocal: true, isReadOnly: false, supportsExclusiveRenaming: true, supportsHardLinks: true,
        availableBytes: 1 << 40)
    let drive: URL
    var volume = FakeVolumes.external
    var sameVolume = false

    init(drive: URL, volume: StorageVolume = FakeVolumes.external, sameVolume: Bool = false) {
        self.drive = drive
        self.volume = volume
        self.sameVolume = sameVolume
    }

    func volume(of url: URL) throws -> StorageVolume {
        var thisMac = Self.external
        thisMac.identifier = 1
        guard url.resolvingSymlinksInPath().path.hasPrefix(drive.resolvingSymlinksInPath().path) else { return thisMac }
        var chosen = volume
        if sameVolume { chosen.identifier = thisMac.identifier }
        return chosen
    }
}
