import Foundation

/// A single candidate in picker order, including any final ID chosen for Keep both copies.
/// A display name can repeat across source folders and must never be used as a destination ID.
struct WallpaperImportOutcome: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case added, replaced, identical, skipped, cancelled, changed
        case failed(String)
    }

    let source: String
    let destinationID: String?
    let kind: Kind

    init(source: String, destinationID: String? = nil, kind: Kind) {
        self.source = source
        self.destinationID = destinationID
        self.kind = kind
    }
}
