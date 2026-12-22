import Foundation

/// One silent, paused playlist successor per display. Its first-frame wait outlives
/// adoption and is answered by that same surface, even if its successor is now loading.
@MainActor
final class NativeVideoPreparations {
    var refreshSound: (() -> Void)?
    /// The clip a playlist shows next on a display, opened and paused on its first frame behind the
    /// one playing. `shown` from the end of that one until the bridge offers this one.
    struct NextClip {
        let surface: NativeVideoSurface
        let descriptor: BridgeNativeVideoWallpaper
        /// The sound of the clip before it when `descriptor` was read; see `soundOffer(of:)`.
        let soundBefore: ClipSound
        let soundRevision: UInt64
        var shown = false
        var expiry: Task<Void, Never>?
    }
    struct ClipSound: Equatable {
        let volume: Float
        let muted: Bool
        init(_ wallpaper: BridgeNativeVideoWallpaper) {
            volume = wallpaper.volume
            muted = wallpaper.muted
        }
    }
    var nextClips: [UInt32: NextClip] = [:]
    private struct PictureWait {
        var listeners: [CheckedContinuation<Bool, Never>]
        let expiry: Task<Void, Never>
    }
    private var pictureWaits: [ObjectIdentifier: PictureWait] = [:]
    var nextClipRequests: [UInt32: UInt64] = [:]
    private var nextClipSerial: UInt64 = 0
    /// Moves when the sound of every wallpaper changes (`soundPolicyChanged()`).
    private(set) var soundRevision: UInt64 = 0
    /// As long as a wallpaper prepared for another desktop gets.
    static let pictureLimit = Duration.seconds(90)

    func begin(_ wallpaper: BridgeNativeVideoWallpaper) -> UInt64? {
        let displayID = wallpaper.displayId
        if let next = nextClips[displayID], next.shown || matches(wallpaper) { return nil }
        discardNext(on: displayID)
        nextClipSerial &+= 1
        nextClipRequests[displayID] = nextClipSerial
        return nextClipSerial
    }

    func matches(_ wallpaper: BridgeNativeVideoWallpaper) -> Bool {
        guard let clip = nextClips[wallpaper.displayId] else { return false }
        return clip.descriptor.wallpaperId == wallpaper.wallpaperId
            && clip.descriptor.admissionKey == wallpaper.admissionKey
    }

    func closeAll() {
        nextClipRequests.removeAll()
        for id in Array(nextClips.keys) { removeNext(on: id) }
    }

    func refreshTrimRange(_ wallpaperID: String?, store trimStore: VideoTrimStore) {
        for clip in nextClips.values where wallpaperID == nil || clip.descriptor.wallpaperId == wallpaperID {
            clip.surface.setTrimRange(trimStore.trimRange(for: clip.descriptor.wallpaperId))
        }
    }

    /// Whether the clip prepared for `displayID` comes to its picture: answers once it has one, also
    /// as the live clip when the display changed to it before that, or once it failed or was let
    /// go. At once when none is prepared. One still without a picture after `limit` is let go; the
    /// live clip has a watch of its own for that (`armFirstFrameWatch`). It goes on when its caller
    /// is cancelled, which the preparation of the clip after it does.
    func nextHasPicture(
        _ wallpaper: String, on displayID: UInt32, limit: Duration = NativeVideoPreparations.pictureLimit
    ) async -> Bool {
        guard let next = nextClips[displayID], next.descriptor.wallpaperId == wallpaper else { return false }
        let surface = next.surface
        if surface.isReadyForDisplay { return true }
        let key = ObjectIdentifier(surface)
        return await withCheckedContinuation { continuation in
            if pictureWaits[key] != nil {
                pictureWaits[key]?.listeners.append(continuation)
                return
            }
            let expiry = Task { @MainActor [weak self, weak surface] in
                do { try await Task.sleep(for: limit) } catch { return }
                guard let self, let surface, self.nextClips[displayID]?.surface === surface else { return }
                self.removeNext(on: displayID)
            }
            pictureWaits[key] = PictureWait(listeners: [continuation], expiry: expiry)
        }
    }

    /// Adoption moves the callbacks to the live surface. Its own first-frame timeout then owns
    /// failure. Both paths answer the same wait without polling or ending a later preparation.
    func finishPictureWait(for surface: NativeVideoSurface, ready: Bool) {
        guard let wait = pictureWaits.removeValue(forKey: ObjectIdentifier(surface)) else { return }
        wait.expiry.cancel()
        for listener in wait.listeners { listener.resume(returning: ready) }
    }

    /// Lets go of the clip prepared for `displayID`, unless it is showing already.
    func discardNext(on displayID: UInt32) {
        nextClipRequests[displayID] = nil
        if nextClips[displayID]?.shown == false { removeNext(on: displayID) }
    }

    func discardEveryNext() {
        for displayID in Set(nextClips.keys).union(nextClipRequests.keys) { discardNext(on: displayID) }
    }

    func removeNext(on displayID: UInt32) {
        guard let next = nextClips.removeValue(forKey: displayID) else { return }
        next.expiry?.cancel()
        finishPictureWait(for: next.surface, ready: false)
        next.surface.stop()
        // The clip before it is heard again.
        if next.shown { refreshSound?() }
    }

    /// `next` as far as being heard goes, once it is shown. Its descriptor was read when it was
    /// prepared, paused; it plays now, unless its display is paused. When the sound of the clip before it or of every wallpaper
    /// has changed since (the user muted them, another app plays), it stays silent until the bridge
    /// offers it.
    private func soundOffer(of next: NextClip, current: BridgeNativeVideoWallpaper?, paused: Bool) -> BridgeNativeVideoWallpaper {
        var offer = next.descriptor
        offer.paused = paused
        if next.soundRevision != soundRevision || current.map(ClipSound.init) != next.soundBefore {
            offer.muted = true
        }
        return offer
    }

    func overlaySound(
        on offers: inout [UInt32: BridgeNativeVideoWallpaper],
        surfaces: inout [UInt32: NativeVideoSurface], paused: (UInt32) -> Bool
    ) {
        for (id, next) in nextClips where next.shown {
            surfaces[id]?.setVolume(offers[id]?.volume ?? 1, muted: true)
            surfaces[id] = next.surface
            offers[id] = soundOffer(of: next, current: offers[id], paused: paused(id))
        }
    }

    /// Every wallpaper was muted, turned down or let be heard again. The live clips follow the
    /// bridge; what a next clip was prepared with is out of date.
    func soundPolicyChanged() {
        soundRevision &+= 1
        if nextClips.values.contains(where: \.shown) { refreshSound?() }
    }

    /// Whether `wallpaper` is already on screen ahead of the change to it, so there is no gap to cover.
    func showsNext(_ wallpaper: String, on displayID: UInt32) -> Bool {
        guard let next = nextClips[displayID] else { return false }
        return next.shown && next.descriptor.wallpaperId == wallpaper
    }

}
