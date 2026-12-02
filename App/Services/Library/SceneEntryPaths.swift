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
  ///
  /// The extension is whatever follows the last dot of the entry's file name, unless that dot
  /// begins the name, and the rest of the entry is kept as written: that is all the renderer's
  /// own extension replacement does. Foundation's path extension refuses a space, a trailing dot
  /// or a text-direction mark and drops a trailing slash, so it names files the renderer never
  /// opens.
  static func resolved(for entry: String) -> (package: String, description: String) {
    let declared = (entry.isEmpty ? defaultEntry : entry).unicodeScalars
    let name = declared[(declared.lastIndex(of: "/").map(declared.index(after:)) ?? declared.startIndex)...]
    var stem = declared[...]
    if let dot = name.lastIndex(of: "."), dot != name.startIndex { stem = declared[..<dot] }
    return (String(stem) + ".pkg", String(stem) + ".json")
  }
}
