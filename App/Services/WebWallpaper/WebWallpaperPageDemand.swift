/// What a web page asks its host for, from what is true of it now: captured audio for its audio
/// listener, media state for its media listeners, and silence for an audio listener that no
/// captured audio reaches.
struct WebWallpaperPageDemand {
    /// The page has loaded and the host has not suspended it.
    let live: Bool
    /// The user paused the wallpaper.
    let userPaused: Bool
    /// The page registered an audio listener.
    let audioListener: Bool
    /// The page registered a media listener.
    let mediaListener: Bool
    /// The user turned Audio response on for this wallpaper.
    let audioResponse: Bool
    /// The user turned media integration on.
    let mediaIntegration: Bool

    /// Captured audio. The renderer stops capturing for a wallpaper the user paused, so nothing is
    /// polled for it.
    var audio: Bool { live && !userPaused && audioListener && audioResponse }

    var media: WebWallpaperPage.MediaDemand {
        WebWallpaperPage.MediaDemand(
            listening: live && mediaListener, consuming: live && mediaListener && mediaIntegration)
    }

    /// Silence, once a second while the page plays, for an audio listener that Audio response
    /// being off keeps captured audio from.
    var feedsSilence: Bool { live && !userPaused && audioListener && !audioResponse }
}
