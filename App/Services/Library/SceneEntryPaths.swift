import Foundation

/// The files a scene's declared entry resolves to. The renderer replaces the entry's extension
/// with `pkg` for the package and with `json` for the scene description, so `scene.json` resolves
/// to `scene.pkg` and `scene.json`, and an entry without an extension such as `main` resolves to
/// `main.pkg` and `main.json`. A manifest without an entry means `scene.json`, as it does there.
///
/// Import, playback preflight, live preview and the compatibility check all read a scene the way
/// the renderer does through this, so a wallpaper one of them accepts is not rejected by another
/// for naming its entry differently from the files it actually ships.
enum SceneEntryPaths {
  static let defaultEntry = "scene.json"

  /// The entry's package and scene description, relative to the project folder.
  static func resolved(for entry: String) -> (package: String, description: String) {
    let stem = ((entry.isEmpty ? defaultEntry : entry) as NSString).deletingPathExtension
    return (stem + ".pkg", stem + ".json")
  }
}
