import AppKit
import Darwin

/// What macOS chose, independently of the app's own Light or Dark override.
@MainActor
enum WallpaperSystemAppearance {
    static var isDark: Bool {
        resolve(application: NSApp, systemDark: readSystemDark?(),
                storedStyle: UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String)
    }

    /// Control Center can leave AppleInterfaceStyle at Dark after AppKit has already changed
    /// to Light. Consult the stored preference only when no live reading is available.
    static func resolve(application: (any NSAppearanceCustomization)?,
                        systemDark: @autoclosure () -> Bool?,
                        storedStyle: @autoclosure () -> String?) -> Bool {
        if let application {
            if application.appearance == nil {
                if let match = application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) {
                    return match == .darkAqua
                }
            } else if let dark = systemDark() {
                return dark
            }
        }
        return storedStyle() == "Dark"
    }

    /// With a fixed app theme AppKit reports the override for all windows and popovers.
    /// Look up SkyLight's read-only getter in the already loaded images only in this case.
    private typealias ReadSystemDark = @convention(c) () -> Bool
    private static let readSystemDark: ReadSystemDark? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSGetAppearanceThemeLegacy") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ReadSystemDark.self)
    }()
}
