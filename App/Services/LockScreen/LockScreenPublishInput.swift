import Foundation

/// One committed wallpaper as the service publishes it on one display: where its project and
/// shared assets are, and every setting its published scene carries. An update that resolves the
/// same inputs as the one before publishes nothing new.
struct LockScreenPublishInput: Equatable, Sendable {
  var content: LockScreenContent = .desktop
  var followsDesktop: Bool
  var displayID: UInt32
  var displayUUID: String
  var wallpaperID: String
  var title: String
  var projectPath: String
  var assetsPath: String
  var fps: UInt32
  var scalingMode: Int32
  var scalingFactor: Double
  /// Part of the input, so moving a wallpaper on its display republishes a revision.
  var framing: LockScreenFraming
  var propertiesJSON: String?
  var paused: Bool
  /// Wallpaper Engine's options as saved, the scene quality (scenes) and the scheme-colour
  /// border (videos): what the lock screen shows is the saved look.
  var engineOptions: WallpaperEngineOptions? = nil
  var sceneQuality: SceneQualitySettings? = nil
  var borderColor: [Double]? = nil
  var mediaIntegrationEnabled: Bool = false
  var audioResponseEnabled: Bool = false
  var renderScale: Double = 1.0
  var language: String = "en-us"
}
