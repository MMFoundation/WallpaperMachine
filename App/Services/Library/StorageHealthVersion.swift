import CryptoKit
import Darwin
import Foundation

/// Short-lived evidence for an item in a cleanup report. A folder's timestamp alone
/// cannot detect changes to its files. Take a compact stamp of the files during the
/// same walk that measures the folder, without keeping a path list in the report.
struct StorageHealthVersion: Equatable, Hashable, Sendable {
    let node: Node
    let descendants: Data

    struct Node: Equatable, Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let changed: Int
        let nanoseconds: Int
        let bytes: Int64
        let isDirectory: Bool

        static func read(_ url: URL) -> Self? {
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            guard isDirectory || info.st_mode & S_IFMT == S_IFREG,
                  access(url.path, isDirectory ? R_OK | X_OK : R_OK) == 0 else { return nil }
            return Self(device: info.st_dev, inode: info.st_ino,
                        changed: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec,
                        bytes: info.st_size, isDirectory: isDirectory)
        }
    }

    /// Unreadable subtrees, links, placeholders and partial enumerations cannot prove
    /// ownership. The caller may still show measurements but cannot remove the item.
    static func read(_ url: URL, visit: (URL, Node) -> Void = { _, _ in }) -> Self? {
        guard let root = Node.read(url) else { return nil }
        guard root.isDirectory else { return Self(node: root, descendants: Data()) }
        var complete = true
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [],
            errorHandler: { _, _ in complete = false; return false }
        ) else { return nil }
        var entries: [String] = []
        let prefix = url.path.count + 1
        for case let child as URL in walker {
            guard !Task.isCancelled else { return nil }
            let name = child.lastPathComponent
            guard !(name.hasPrefix(".") && name.hasSuffix(".icloud")),
                  let node = Node.read(child) else { complete = false; continue }
            visit(child, node)
            let path = child.path.dropFirst(prefix)
            entries.append("\(path)\0\(node.device):\(node.inode):\(node.changed):\(node.nanoseconds):\(node.bytes)")
        }
        guard complete, Node.read(url) == root else { return nil }
        let stamp = Data(entries.sorted().joined(separator: "\0").utf8)
        return Self(node: root, descendants: Data(SHA256.hash(data: stamp)))
    }
}
