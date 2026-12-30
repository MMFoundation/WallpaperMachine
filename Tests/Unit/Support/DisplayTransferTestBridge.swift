import Foundation
@testable import WallpaperMachine

/// A two-display bridge that really updates assignment snapshots without any desktop windows.
@MainActor
final class DisplayTransferTestBridge: LayoutSnapshotBridge {
    var assignments = ["primary": "a", "secondary": "b"]
    var playbackState: BridgePlaybackState = .paused
    var eligible = Set(["primary", "secondary"])
    var dirtyWallpapers = Set<String>()
    var draftProperties: [String: [BridgePropertyDescriptor]] = [:]
    /// All journal holds. Only the assigned subset appears in the banner.
    var held: [String] = []
    private(set) var savedAssignments: [(display: String, wallpaper: String?)] = []
    var unsupported = Set<String>()
    var failOnce: String?
    var failAfterMutation = false
    var beforeApply: (@MainActor () async -> Void)?
    var beforeDisplayRefresh: (@MainActor () async -> Void)?
    private(set) var volumeEdits: [(String, String, Float)] = []
    /// The id CoreGraphics gives a display, worded into its title the way the renderer does
    /// (`primary (7 - Primary)`), for tests that reach a display by that id. Empty by default,
    /// which leaves the bare ids as titles.
    var physicalIDs: [String: UInt32] = [:]
    /// What the settings snapshot reports about each running scene.
    var sceneUpdateModes: [BridgeSceneUpdateModeReport] = []
    /// Displays that mirror another (`["secondary": "primary"]`). A mirror holds no assignment
    /// of its own: it shows the wallpaper of the display it mirrors, as the real bridge reports.
    var mirrors: [String: String] = [:]
    /// Every eject and apply that reached the bridge, in order (`eject primary a`, `apply primary a`).
    private(set) var events: [String] = []
    private var selected = "a"
    private var edits: [String: [String: Bool]] = [:]
    private(set) var applications: [(String, String)] = []
    /// Whether each apply that reached the bridge came from the user, in order.
    private(set) var applyRequests: [Bool] = []
    /// Every `(display, wallpaper)` the store asked to take off a display, in order.
    private(set) var ejections: [(String, String)] = []
    /// What an eject throws instead of taking the wallpaper off the display.
    var ejectFailure: Error?
    /// Runs after the renderer has let go, before the caller can recycle the directory.
    var whileEjecting: (@MainActor () -> Void)?
    /// What reading a scene answers, and the scenes read, in order. Nil answers throw.
    var sceneCapabilityAnswer: BridgeSceneCapability?
    private(set) var sceneCapabilityReads: [String] = []
    /// Runs while a scene is being read, as the user may act during that wait.
    var whileReadingScene: (@MainActor () -> Void)?

    func installProjects(in library: URL) throws {
        for id in ["a", "b", "c"] {
            let folder = library.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"type":"web","title":"Fixture","file":"index.html"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try Data("<!doctype html><title>Fixture</title>".utf8).write(to: folder.appendingPathComponent("index.html"))
        }
    }

    private func title(_ display: String) -> String {
        physicalIDs[display].map { "\(display) (\($0) - \(display == "primary" ? "Primary" : "Secondary"))" } ?? display
    }

    private func currentOptions(_ id: String) -> BridgeWallpaperOptionsSnapshot {
        BridgeSnapshotFixtures.options(wallpaperId: id, title: id, kind: .webpage,
            dirty: dirtyWallpapers.contains(id), properties: draftProperties[id] ?? [],
            displayConfigurations: ["primary", "secondary"].map { display in
                .init(displayId: display, title: title(display), enabled: edits[id]?[display] ?? (assignments[display] == id),
                      scalingMode: .fill, scalingFactor: 1, framing: .centered, targetFps: 30,
                      maxFps: 60, muted: true, volume: 0, dirty: false, canRestoreDefaults: false)
            })
    }
    var currentBundle: BridgeSnapshotBundle {
        .init(app: .init(playbackState: playbackState, selectedWallpaperId: selected, activeWallpaperIds: Array(Set(assignments.values)), errors: [],
                         heldWallpaperIds: held.filter { assignments.values.contains($0) }, allHeldWallpaperIds: held),
            library: .init(wallpapers: ["a", "b", "c"].map { id in
                .init(id: id, title: id == "a" ? "Ocean <img src=x>" : id, kind: .webpage, supported: !unsupported.contains(id),
                      active: assignments.values.contains(id), selected: selected == id, previewPath: nil)
            }, scanStatus: .init(scanning: false, done: 3, total: 3), sceneCount: 0, videoCount: 0, webpageCount: 3, unknownCount: 0),
            wallpaperOptions: currentOptions(selected), monitorInformation: .init(rows: ["primary", "secondary"].map { display in
                let shown = mirrors[display].flatMap { assignments[$0] } ?? assignments[display] ?? ""
                return .init(displayId: display, title: title(display), wallpaperId: shown, wallpaperTitle: shown,
                      mirrorTargetDisplayId: mirrors[display], mirrorTargetTitle: mirrors[display].map(title),
                      scalingMode: "fill", targetFps: "30", audioResponse: false)
            }), settings: BridgeSnapshotFixtures.settings(displays: ["primary", "secondary"].map { display in
                .init(displayId: display, title: title(display), enabled: eligible.contains(display),
                      mode: mirrors[display] == nil ? .standalone : .mirror,
                      mirrorTargets: mirrors[display].map { [$0] } ?? [], selectedMirrorTarget: mirrors[display],
                      scalingMode: .fill, scalingFactor: 1, targetFps: 30, maxFps: 60, muted: true, volume: 0)
            }, sceneUpdateModes: sceneUpdateModes))
    }
    private var mutation: BridgeWallpaperMutationBundle {
        let bundle = currentBundle
        return .init(app: bundle.app, library: bundle.library, wallpaperOptions: bundle.wallpaperOptions!,
                     monitorInformation: bundle.monitorInformation, settings: bundle.settings)
    }
    override func bootstrap() async throws -> BridgeSnapshotBundle { currentBundle }
    override func selectWallpaper(id: String) async throws -> BridgeSnapshotBundle { selected = id; return currentBundle }
    override func allSnapshots() async throws -> BridgeSnapshotBundle { currentBundle }
    override func refreshDisplays() async throws -> BridgeSnapshotBundle {
        await beforeDisplayRefresh?()
        return currentBundle
    }
    override func setDisplayVolume(wallpaperId: String, displayId: String, volume: Float) async throws -> BridgeWallpaperMutationBundle {
        volumeEdits.append((wallpaperId, displayId, volume))
        return mutation
    }
    override func sceneCapability(wallpaperId: String) async throws -> BridgeSceneCapability {
        sceneCapabilityReads.append(wallpaperId)
        whileReadingScene?()
        guard let sceneCapabilityAnswer else { throw WallpaperActionError(message: "no scene probe in this test") }
        return sceneCapabilityAnswer
    }
    /// Set to make the next rescans of the library fail, as a folder that cannot be read does.
    var libraryRefreshFailure: Error?
    /// A second import can finish after the removal but before the rescan returns.
    var whileRefreshingLibrary: (@MainActor () -> Void)?
    var beforeLibraryReply: (@MainActor () async -> Void)?
    override func refreshLibrary() async throws -> BridgeSnapshotBundle {
        if let libraryRefreshFailure { throw libraryRefreshFailure }
        whileRefreshingLibrary?()
        let snapshot = currentBundle
        await beforeLibraryReply?()
        return snapshot
    }
    override func wallpaperOptionsSnapshot(wallpaperId: String) async throws -> BridgeWallpaperOptionsSnapshot { currentOptions(wallpaperId) }
    override func assignSavedWallpaper(displayId: String, physicalDisplayId: UInt32?, expectedWallpaperId: String?,
                                       wallpaperId: String?) async throws -> BridgeSnapshotBundle {
        guard assignments[displayId] == expectedWallpaperId, eligible.contains(displayId),
              mirrors[displayId] == nil, physicalDisplayId == physicalIDs[displayId] else {
            throw WallpaperDisplayLayoutError.changed
        }
        savedAssignments.append((displayId, wallpaperId))
        guard let wallpaperId else {
            if let expectedWallpaperId {
                _ = try await ejectWallpaperFromDisplay(displayId: displayId, wallpaperId: expectedWallpaperId)
            }
            return currentBundle
        }
        if let beforeApply { await beforeApply() }
        guard assignments[displayId] == expectedWallpaperId, eligible.contains(displayId),
              mirrors[displayId] == nil, physicalDisplayId == physicalIDs[displayId] else {
            throw WallpaperDisplayLayoutError.changed
        }
        applyRequests.append(false)
        let fail = "\(displayId)=\(wallpaperId)" == failOnce
        if fail { failOnce = nil }
        if fail && !failAfterMutation { throw CocoaError(.fileWriteUnknown) }
        assignments[displayId] = wallpaperId
        applications.append((displayId, wallpaperId))
        events.append("apply \(displayId) \(wallpaperId)")
        if fail { throw CocoaError(.fileWriteUnknown) }
        return currentBundle
    }
    override func setDisplayConfigEnabled(wallpaperId: String, displayId: String, enabled: Bool) async throws -> BridgeWallpaperMutationBundle {
        selected = wallpaperId
        edits[wallpaperId, default: [:]][displayId] = enabled
        return mutation
    }
    override func applyWallpaperOptions(wallpaperId: String, userInitiated: Bool) async throws -> BridgeWallpaperMutationBundle {
        if let beforeApply { await beforeApply() }
        applyRequests.append(userInitiated)
        // Like the engine: only the user applying a held wallpaper lifts its hold.
        if userInitiated { held.removeAll { $0 == wallpaperId } }
        let changes = edits[wallpaperId] ?? [:]
        let fail = changes.keys.contains { "\($0)=\(wallpaperId)" == failOnce }
        if fail { failOnce = nil }
        if fail && !failAfterMutation { throw CocoaError(.fileWriteUnknown) }
        for (display, enabled) in changes {
            if enabled { assignments[display] = wallpaperId }
            else if assignments[display] == wallpaperId { assignments[display] = nil }
            applications.append((display, wallpaperId))
            events.append("apply \(display) \(wallpaperId)")
        }
        edits[wallpaperId] = nil
        if fail { throw CocoaError(.fileWriteUnknown) }
        return mutation
    }
    override func ejectWallpaperFromDisplay(displayId: String, wallpaperId: String) async throws -> BridgeDisplayMutationBundle {
        if let ejectFailure { throw ejectFailure }
        events.append("eject \(displayId) \(wallpaperId)")
        ejections.append((displayId, wallpaperId))
        if assignments[displayId] == wallpaperId { assignments[displayId] = nil }
        whileEjecting?()
        let value = currentBundle
        return .init(app: value.app, library: value.library, monitorInformation: value.monitorInformation, settings: value.settings)
    }
}
