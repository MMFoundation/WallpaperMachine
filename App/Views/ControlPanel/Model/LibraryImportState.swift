import Foundation

/// What the import pill and its popover show about the app's import: running, its status line, and
/// the report of the one that just finished.
struct LibraryImportState: Equatable, Sendable {
  struct Report: Equatable, Sendable {
    var imported: Int
    var skipped: Int
    /// One reason for each source that could not be imported.
    var failures: [String]
    var cancelled: Bool
    var outcomes: [WallpaperImportOutcome] = []
    var awaitingRefresh = false

    /// Reveal only IDs we actually installed. Skipped rows can point to their
    /// own existing copies separately. Never guess a destination from the name.
    var importedIDs: [String] {
      guard !awaitingRefresh else { return [] }
      var seen = Set<String>()
      return outcomes.compactMap { row in
        guard row.kind == .added || row.kind == .replaced,
          let id = row.destinationID, seen.insert(id).inserted else { return nil }
        return id
      }
    }

    /// A failure or a cancellation: the pill asks for a look.
    var needsAttention: Bool {
      !failures.isEmpty || cancelled || awaitingRefresh || outcomes.contains { $0.kind == .changed }
    }

    /// How many were imported and skipped, and that the import was cancelled when it was.
    @MainActor
    var summary: String {
      if awaitingRefresh && imported > 0 { return L("Copied · waiting for refresh") }
      if !failures.isEmpty {
        return L("\(imported) imported · \(skipped) skipped · \(failures.count) failed")
      }
      return cancelled
        ? L("\(imported) imported · \(skipped) skipped · Cancelled")
        : L("\(imported) imported · \(skipped) skipped")
    }
  }

  var isBusy: Bool
  /// The store's progress line while it runs; it can outlive the run.
  var status: String
  /// The last finished import's outcome, until the next one starts.
  var report: Report?
  var hasUnseenReport = false

  static let idle = LibraryImportState(isBusy: false, status: "", report: nil)
}
