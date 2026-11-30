import Foundation

/// The scenes each native mode shows, as the resolver found them before any file is staged.
struct LockScreenSceneResolution {
  /// Each scene with what shows it: the desktop's first, then the lock screen's own, then the
  /// screen saver's.
  var scenes: [(content: LockScreenContent, record: BridgeLockScreenScene)] = []
  /// Why a mode shows nothing of its own this time; the other mode goes on without it.
  var lockScreenError: String?
  var screenSaverError: String?
  /// Whether a mode shows something other than the desktop on a display, which makes its list of
  /// scenes explicit in the manifest even when it is empty.
  var lockScreenIsIndependent = false
  var screenSaverIsIndependent = false
}
