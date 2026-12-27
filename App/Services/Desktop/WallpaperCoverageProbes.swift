import AppKit

/// Invisible window just above the wallpaper whose occlusion tells whether other
/// windows cover a display's working area.
@objc(MWEWallpaperCoverageProbeWindow)
final class WallpaperCoverageProbeWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Tells which displays have their working area covered by other windows.
///
/// AppKit reports a wallpaper window visible while any pixel of it shows, and
/// the strip under the translucent menu bar and a zoomed window's rounded
/// corners always show. So one probe per display covers that display's
/// `visibleFrame` (the screen minus the menu bar and a shown Dock) inset by
/// `edgeMargin`, and the display counts as covered once AppKit reports the
/// probe occluded. The probe is fully transparent and ignores the mouse, so a
/// click on the desktop still reaches Finder. Its occlusion changes post
/// `NSWindow.didChangeOcclusionStateNotification`, which the presentation
/// policy already observes, so nothing polls. `AppRuleMonitor` observes the same
/// changes to notice the app in front minimizing or closing the window over the desktop.
@MainActor
final class WallpaperCoverageProbes {
    /// Wide enough for the rounded corners of a zoomed window and the margins
    /// macOS leaves around tiled windows at the screen edges.
    static let edgeMargin: CGFloat = 32

    private var probes: [UInt32: WallpaperCoverageProbeWindow] = [:]

    /// Places, moves or removes probes so each connected display has one.
    func sync() {
        var seen: Set<UInt32> = []
        for screen in NSScreen.screens {
            guard let displayID = SystemDisplays.id(of: screen),
                  let frame = Self.probeFrame(for: screen.visibleFrame) else { continue }
            seen.insert(displayID)
            if let probe = probes[displayID] {
                if probe.frame != frame { probe.setFrame(frame, display: false) }
            } else {
                probes[displayID] = Self.makeProbe(frame: frame)
            }
        }
        for (displayID, probe) in probes where !seen.contains(displayID) {
            probe.orderOut(nil)
            probe.close()
            probes[displayID] = nil
        }
    }

    func removeAll() {
        for probe in probes.values {
            probe.orderOut(nil)
            probe.close()
        }
        probes.removeAll()
    }

    /// Displays whose probe AppKit reports hidden. A display without a probe is
    /// never reported covered.
    func coveredDisplayIDs() -> Set<UInt32> {
        Set(probes.filter { !$0.value.occlusionState.contains(.visible) }.map(\.key))
    }

    /// A missing probe gives no information about the working area.
    func occlusionState(on displayID: UInt32) -> NSWindow.OcclusionState? {
        probes[displayID]?.occlusionState
    }

    /// Replaces a display's probe when AppKit reports it hidden although the windows on screen
    /// leave part of its area free, and says whether it did. After a swipe past a full-screen
    /// app AppKit can keep the answer from that Space, and only a new window gets a new one.
    func replaceStaleProbe(on displayID: UInt32) -> Bool {
        guard let probe = probes[displayID], !probe.occlusionState.contains(.visible),
              let windows = Self.windowsOverDesktop(),
              Self.leavesUncovered(Self.windowServerRect(probe.frame), by: windows) else { return false }
        probe.orderOut(nil)
        probe.close()
        probes[displayID] = Self.makeProbe(frame: probe.frame)
        return true
    }

    /// Whether `windows` leave a part of `area` free that is more than a rounded edge: room for a
    /// square with sides of `edgeMargin`.
    ///
    /// It tracks where the corner of such a square could lie rather than which parts are free: the
    /// windows can cut one opening into slices that are each too thin for the square.
    static func leavesUncovered(_ area: CGRect, by windows: [CGRect]) -> Bool {
        let side = edgeMargin
        guard area.width > side, area.height > side else { return false }
        var free = [CGRect(x: area.minX, y: area.minY, width: area.width - side, height: area.height - side)]
        for window in windows where !window.isEmpty {
            let taken = CGRect(
                x: window.minX - side, y: window.minY - side, width: window.width + side, height: window.height + side)
            free = free.flatMap { rect -> [CGRect] in
                let hit = rect.intersection(taken)
                guard !hit.isEmpty else { return [rect] }
                return [
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: hit.minY - rect.minY),
                    CGRect(x: rect.minX, y: hit.maxY, width: rect.width, height: rect.maxY - hit.maxY),
                    CGRect(x: rect.minX, y: hit.minY, width: hit.minX - rect.minX, height: hit.height),
                    CGRect(x: hit.maxX, y: hit.minY, width: rect.maxX - hit.maxX, height: hit.height),
                ].filter { $0.width > 0 && $0.height > 0 }
            }
        }
        return !free.isEmpty
    }

    /// The frames of the windows above the desktop, in window-server coordinates; nil without the
    /// window server's answer. The list does not say which windows are see-through, so all but the
    /// Dock's count: it keeps a clear window over the whole screen.
    private static func windowsOverDesktop() -> [CGRect]? {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .map(\.processIdentifier)
        return windows.compactMap { window in
            guard let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= 0,
                  let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, !dock.contains(owner),
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0
            else { return nil }
            return (window[kCGWindowBounds as String] as? NSDictionary)
                .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        }
    }

    /// AppKit measures up from the bottom of the first screen, the window server down from its top.
    private static func windowServerRect(_ frame: NSRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The working area inset by `edgeMargin`, or nil when nothing would remain.
    static func probeFrame(for visibleFrame: NSRect, margin: CGFloat = edgeMargin) -> NSRect? {
        let frame = visibleFrame.insetBy(dx: margin, dy: margin)
        return frame.width > 0 && frame.height > 0 ? frame : nil
    }

    private static func makeProbe(frame: NSRect) -> WallpaperCoverageProbeWindow {
        let probe = WallpaperCoverageProbeWindow(
            contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        // Just above the wallpaper windows and below Finder's desktop icons.
        probe.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        probe.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        probe.isOpaque = false
        probe.backgroundColor = .clear
        probe.alphaValue = 0
        probe.hasShadow = false
        probe.ignoresMouseEvents = true
        probe.isReleasedWhenClosed = false
        probe.isRestorable = false
        probe.canHide = false
        probe.hidesOnDeactivate = false
        probe.isExcludedFromWindowsMenu = true
        probe.animationBehavior = .none
        probe.orderFrontRegardless()
        return probe
    }
}
