import AppKit
import Darwin
import QuartzCore

/// Keeps a wallpaper window’s live surfaces in WindowServer transitions.
@MainActor
enum WallpaperWindowComposition {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetTags = @convention(c) (Int32, UInt32, UnsafePointer<UInt32>, Int32) -> Int32

    private struct API {
        let connection: Connection
        let setTags: SetTags

        init?() {
            guard let framework = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
            else { return nil }
            guard let connection = dlsym(framework, "SLSMainConnectionID"),
                  let setTags = dlsym(framework, "SLSSetWindowTags") else {
                dlclose(framework)
                return nil
            }
            self.connection = unsafeBitCast(connection, to: Connection.self)
            self.setTags = unsafeBitCast(setTags, to: SetTags.self)
            // Keep this single framework reference alive with its function pointers.
        }
    }

    private static let api = API()

    /// Scene windows are created in the renderer. It announces their content
    /// layers on the main thread before ordering a new window onto the desktop.
    static func observeScenes(on center: NotificationCenter) -> [(NotificationCenter, NSObjectProtocol)] {
        let scenes = SceneWindows()
        let installed = center.addObserver(
            forName: WallpaperSwitchHoldNotification.layerInstalled, object: nil, queue: nil
        ) { note in
            MainActor.assumeIsolated { scenes.installed(note) }
        }
        let resized = center.addObserver(
            forName: NSWindow.didEndLiveResizeNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated { scenes.resized(note.object as? NSWindow) }
        }
        return [(center, installed), (center, resized)]
    }

    @MainActor
    private final class SceneWindows {
        // Weak membership survives a layer replacement without keeping retired
        // windows alive or registering additional observers on each switch.
        private let windows = NSHashTable<NSWindow>.weakObjects()

        func installed(_ note: Notification) {
            guard let layer = note.object as? CAMetalLayer,
                  let reason = note.userInfo?[WallpaperSwitchHoldNotification.reasonKey] as? String,
                  WallpaperSwitchHoldNotification.Reason(rawValue: reason) != nil,
                  let window = SystemPinnableWindow.host(of: layer),
                  window.contentView?.layer === layer else { return }
            windows.add(window)
            // Keep the synchronous renderer notification free of bridge calls.
            WallpaperWindowComposition.preserveLiveSurfaces(in: window)
        }

        func resized(_ window: NSWindow?) {
            guard let window, windows.contains(window) else { return }
            // AppKit clears the tag after posting didEndLiveResize.
            DispatchQueue.main.async { [weak self, weak window] in
                guard self != nil, let window else { return }
                WallpaperWindowComposition.preserveLiveSurfaces(in: window)
            }
        }
    }

    static func preserveLiveSurfaces(in window: NSWindow) {
        guard let api, let number = UInt32(exactly: window.windowNumber), number > 0 else {
            Task { AppLog.warn("wallpaper: live transition composition is unavailable") }
            return
        }
        // kCGSNeverFlattenSurfacesDuringSwipesTagBit (55). A flattened transition
        // can hold the visible picture while the scene renderer or WebKit continues to run.
        // Set only this bit; replacing the whole tag word would lose AppKit policy.
        // ABI/mechanism reference:
        // https://gist.github.com/avaidyam/d3c76df710651edbf4da56bad3fea9d2
        // Also verified against AppKit's _startLiveResize/_endLiveResize on macOS 27.
        let tags: [UInt32] = [0, 1 << 23]
        let result = api.setTags(api.connection(), number, tags, 64)
        if result != 0 {
            Task { AppLog.warn("wallpaper: live transition composition failed for window \(number): \(result)") }
        }
    }
}
