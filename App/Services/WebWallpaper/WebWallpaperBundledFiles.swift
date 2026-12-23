import Darwin
import Foundation

/// Some web projects ship the image or movie for a file picker in the project itself.
/// Only the page gets this fallback. It is never imported as a user selection.
enum WebWallpaperBundledFiles {
    static func values(in project: URL, properties: String) -> [String: String] {
        let files = WebWallpaperHost.pathProperties(in: properties).filter { $0.kind == .file }
        guard !files.isEmpty,
              let manifest = WallpaperImportService.readManifest(at: project),
              (manifest["type"] as? String)?.lowercased() == "web",
              let general = manifest["general"] as? [String: Any],
              let declared = general["properties"] as? [String: Any] else { return [:] }
        var values: [String: String] = [:]
        for file in files {
            guard let entry = declared[file.id] as? [String: Any],
                  (entry["type"] as? String)?.lowercased() == "file",
                  let name = entry["value"] as? String,
                  let url = media(name, in: project, accepting: file.filter) else { continue }
            values[file.id] = UserAssetImport.pageValue(forPath: url.path)
        }
        return values
    }

    /// Walk literal relative components without following links. Hidden folders include
    /// the host's private staging area for user selections and cannot supply defaults.
    private static func media(_ name: String, in project: URL, accepting filter: UserAssetFilter) -> URL? {
        guard !name.isEmpty, !name.contains("\\"), !name.contains(":"), !name.utf8.contains(0) else { return nil }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
              filter.allowedExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        var url = project
        for (index, component) in parts.enumerated() {
            let last = index == parts.count - 1
            url.appendPathComponent(String(component), isDirectory: !last)
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  info.st_mode & S_IFMT == (last ? S_IFREG : S_IFDIR) else { return nil }
            if last && (info.st_nlink != 1 || info.st_size == 0) { return nil }
        }
        return url
    }
}
