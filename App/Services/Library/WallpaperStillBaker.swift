import Foundation
import Observation

/// Makes a still of every wallpaper that has none, in the background, once the user has said it
/// may: each one is drawn out of sight for a few seconds and one frame of it kept
/// (`WallpaperStillStore`), so the wallpaper carousel shows the wallpaper itself instead of a
/// small preview stretched large. How a wallpaper is drawn is its kind's own matter and the
/// app's to say (`render`): a scene off screen (`SceneStillRenderer`), a web page in a window
/// nobody sees and off the network (`WebStillRenderer`), a video and a still image from their
/// own files.
///
/// Rendering costs GPU time and energy, so nothing is rendered before the user allows it, the
/// user can pause it, and it waits by itself while the Mac is on battery, saving power, hot or
/// unattended (`hold`). One wallpaper is rendered at a time. A wallpaper is tried once: one
/// that fails keeps its preview and is not rendered again by itself.
///
/// A wallpaper that brings the app down while it renders must not do so at every launch. The
/// wallpaper being rendered is written down first; finding that note at the next start means the
/// last run ended mid-render, so that wallpaper is counted as tried and rendering stays paused
/// until the user resumes it.
@MainActor
@Observable
final class WallpaperStillBaker {
    /// The user's answer to the one-time question, or the switch in Settings.
    enum Consent: String, Sendable {
        case allowed, declined
    }

    /// Why rendering waits although it is allowed and not paused.
    enum Hold: Equatable, Sendable {
        case battery, lowPowerMode, heat
        /// The user paused every wallpaper, which is often to free the GPU for something else.
        case wallpapersPaused
        /// Nobody is at the Mac (asleep, locked), or the app is starting or quitting.
        case unattended
    }

    /// How long one wallpaper takes to load, play past its intro and give its frame, for the
    /// estimate the carousel's question gives. A scene and a web page take about this long; a
    /// video or a still image is read much faster.
    nonisolated static let secondsPerWallpaper = 6.0

    struct Status: Equatable, Sendable {
        /// Nil until the user has answered.
        var consent: Consent?
        var isPaused = false
        var hold: Hold?
        /// Wallpapers that can play.
        var total = 0
        /// Those that have a still, or were tried and gave none.
        var done = 0
        var isRendering = false

        var remaining: Int { max(0, total - done) }
        /// Rendering would go on right now if nothing held it.
        var isActive: Bool { consent == .allowed && !isPaused && remaining > 0 }
    }

    nonisolated static let consentKey = "WallpaperMachine.stillRendering"
    nonisolated static let pausedKey = "WallpaperMachine.stillRenderingPaused"
    /// The wallpapers already tried, so one that gives no frame is not rendered at every launch.
    nonisolated static let attemptedKey = "WallpaperMachine.stillRenderingAttempted"
    /// The wallpaper being rendered, cleared when it is done: a crash guard.
    nonisolated static let inProgressKey = "WallpaperMachine.stillRenderingInProgress"
    static let didChangeNotification = Notification.Name("WallpaperMachine.stillRenderingDidChange")

    private(set) var status = Status()

    /// The wallpapers that can play and are not held back, in library order; empty until the
    /// library has loaded.
    @ObservationIgnored var candidates: @MainActor () -> [String] = { [] }
    /// What holds rendering now, or nil.
    @ObservationIgnored var hold: @MainActor () -> Hold? = { nil }
    /// Draws one wallpaper out of sight and returns a picture of it; throws when it gives none,
    /// and `NotNow` when it could not be tried at all.
    @ObservationIgnored var render: @MainActor (String) async throws -> Data = { _ in throw CancellationError() }

    /// The wallpaper could not even be started (the shared scene resources are missing, the
    /// library would not describe it, there is no display for a web page's window): nothing
    /// about the wallpaper itself. It is left for the next launch instead of being counted as
    /// tried.
    struct NotNow: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    @ObservationIgnored private let stills: WallpaperStillStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let center: NotificationCenter
    /// The pause between two wallpapers, so rendering never holds the GPU without a break.
    @ObservationIgnored private let gap: Duration
    @ObservationIgnored private var attempted: Set<String>
    /// Wallpapers that could not be started in this run (`NotNow`), left alone until the next.
    @ObservationIgnored private var deferred = Set<String>()
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// A worker that was told to stop and may still be taking its renderer down; the next one
    /// waits for it, so two wallpapers are never drawn at once.
    @ObservationIgnored private var retiring: Task<Void, Never>?
    /// Moves with every count, so a change of the stills seen by an older count does nothing.
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var stopped = false

    init(
        stills: WallpaperStillStore, defaults: UserDefaults = ClientPreferences.defaults,
        center: NotificationCenter = .default, gap: Duration = .milliseconds(500)
    ) {
        self.stills = stills
        self.defaults = defaults
        self.center = center
        self.gap = gap
        attempted = Set(defaults.stringArray(forKey: Self.attemptedKey) ?? [])
        status.consent = defaults.string(forKey: Self.consentKey).flatMap(Consent.init)
        status.isPaused = defaults.bool(forKey: Self.pausedKey)
        if let interrupted = defaults.string(forKey: Self.inProgressKey) {
            AppLog.warn("wallpaper stills: the last run ended while rendering \(interrupted); rendering is paused")
            attempted.insert(interrupted)
            defaults.set(attempted.sorted(), forKey: Self.attemptedKey)
            defaults.removeObject(forKey: Self.inProgressKey)
            status.isPaused = true
            defaults.set(true, forKey: Self.pausedKey)
        }
    }

    // MARK: The user's choices

    /// Records the answer. Allowing starts rendering when nothing holds it and takes a pause
    /// off; declining stops it and keeps the stills already made.
    func setConsent(_ consent: Consent) {
        defaults.set(consent.rawValue, forKey: Self.consentKey)
        if consent == .allowed { defaults.set(false, forKey: Self.pausedKey) }
        status.consent = consent
        if consent == .allowed { status.isPaused = false }
        announce()
        evaluate()
    }

    /// Pauses rendering until it is resumed, across launches. The wallpaper being drawn is given
    /// up and drawn again later.
    func setPaused(_ paused: Bool) {
        guard paused != status.isPaused else { return }
        defaults.set(paused, forKey: Self.pausedKey)
        status.isPaused = paused
        announce()
        evaluate()
    }

    /// Forgets the answer, the pause and what was tried, as Reset all settings does. The stills
    /// stay: they are a cache of pictures, not a setting.
    func reset() {
        for key in [Self.consentKey, Self.pausedKey, Self.attemptedKey] { defaults.removeObject(forKey: key) }
        attempted = []
        deferred = []
        status.consent = nil
        status.isPaused = false
        announce()
        evaluate()
    }

    // MARK: Following the app

    /// The library, a still or what holds rendering changed: counts again, and starts or stops
    /// the rendering accordingly.
    func evaluate() {
        guard !stopped else { return }
        let wallpapers = candidates()
        generation &+= 1
        let generation = generation
        // A still kept meanwhile (a desktop poster of a wallpaper waiting its turn) counts at once.
        let pending = withObservationTracking {
            pending(in: wallpapers)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                self.evaluate()
            }
        }
        // A wallpaper that left the library is not remembered as tried.
        if !wallpapers.isEmpty {
            let kept = attempted.intersection(wallpapers)
            if kept != attempted {
                attempted = kept
                defaults.set(attempted.sorted(), forKey: Self.attemptedKey)
            }
        }
        let hold = hold()
        var next = status
        next.total = wallpapers.count
        next.done = wallpapers.count - pending.count
        next.hold = next.isActive ? hold : nil
        let runs = next.isActive && hold == nil
        if !runs, let worker {
            worker.cancel()
            retiring = worker
            self.worker = nil
        }
        next.isRendering = runs
        if next != status { status = next }
        if runs, worker == nil {
            let retiring = retiring
            self.retiring = nil
            worker = Task { [weak self] in
                await retiring?.value
                await self?.work()
            }
        }
    }

    /// The app quits: the wallpaper being drawn is given up cleanly, so the next launch does not
    /// take it for one that brought the app down.
    func stop() {
        stopped = true
        generation &+= 1
        worker?.cancel()
        worker = nil
        defaults.removeObject(forKey: Self.inProgressKey)
        if status.isRendering { status.isRendering = false }
    }

    /// Resolves once the rendering under way has ended, so a test never sleeps for it.
    func idle() async {
        while let task = worker ?? retiring {
            await task.value
            if worker == task { worker = nil }
            if retiring == task { retiring = nil }
        }
    }

    // MARK: Rendering

    private func pending(in wallpapers: [String]) -> [String] {
        wallpapers.filter { !attempted.contains($0) && !deferred.contains($0) && stills.still(for: $0) == nil }
    }

    private func work() async {
        while !Task.isCancelled, !stopped, let next = pending(in: candidates()).first {
            defaults.set(next, forKey: Self.inProgressKey)
            var picture: Data?
            do {
                picture = try await render(next)
            } catch is CancellationError {
                // Paused, held or quitting: the wallpaper is drawn again when rendering goes on.
                defaults.removeObject(forKey: Self.inProgressKey)
                return
            } catch let notNow as NotNow {
                AppLog.info("wallpaper stills: \(next) is left for later: \(notNow.reason)")
                defaults.removeObject(forKey: Self.inProgressKey)
                guard !Task.isCancelled, !stopped else { return }
                deferred.insert(next)
                recount()
                continue
            } catch {
                AppLog.info("wallpaper stills: \(next) gave no still: \(error.localizedDescription)")
            }
            defaults.removeObject(forKey: Self.inProgressKey)
            guard !Task.isCancelled, !stopped else { return }
            if let picture { await stills.keepFrame(of: next) { picture }.value }
            attempted.insert(next)
            defaults.set(attempted.sorted(), forKey: Self.attemptedKey)
            recount()
            do { try await Task.sleep(for: gap) } catch { return }
        }
        guard !Task.isCancelled, !stopped else { return }
        worker = nil
        recount()
        if status.isRendering { status.isRendering = false }
    }

    private func recount() {
        let wallpapers = candidates()
        let done = wallpapers.count - pending(in: wallpapers).count
        if status.total != wallpapers.count { status.total = wallpapers.count }
        if status.done != done { status.done = done }
    }

    private func announce() {
        center.post(name: Self.didChangeNotification, object: self)
    }
}

extension WallpaperStillBaker.Hold {
    /// What the system's state holds rendering for, the reason the user can do most about first.
    static func system(
        onBattery: Bool, lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState, wallpapersPaused: Bool = false
    ) -> Self? {
        if wallpapersPaused { return .wallpapersPaused }
        if onBattery { return .battery }
        if lowPowerMode { return .lowPowerMode }
        if thermalState == .serious || thermalState == .critical { return .heat }
        return nil
    }
}

extension WallpaperStillBaker {
    /// Whole minutes `wallpapers` take to render, at least one.
    nonisolated static func estimatedMinutes(wallpapers: Int) -> Int {
        max(1, Int((Double(max(wallpapers, 0)) * secondsPerWallpaper / 60).rounded(.up)))
    }
}
