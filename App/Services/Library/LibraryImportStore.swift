import Foundation
import Observation

/// Runs one library import at a time and keeps its progress and last report. It belongs to the
/// app rather than to the control panel's page, so an import started from the panel, from
/// Finder's Open With or from a drop on the Dock icon runs to the end whether or not the panel
/// stays open.
@MainActor
@Observable
final class LibraryImportStore {
    struct Busy: LocalizedError {
        var errorDescription: String? { String(localized: "An import is already running.") }
    }

    private(set) var isBusy = false
    private(set) var status = ""
    private(set) var report: WallpaperImportService.Report?
    /// Kept by the app so an import finishing with the panel closed is still discoverable.
    private(set) var hasUnseenReport = false
    private(set) var awaitingRefresh = false
    /// Why the last import stopped early. The next import, or the user dismissing it, clears it.
    private(set) var failure: String?
    /// Rescans the library once the files are in. Set by the app delegate once the bridge exists;
    /// nil only in tests that never import.
    @ObservationIgnored var refreshLibrary: (@MainActor () async throws -> Void)?
    /// Loads the files of a project an import replaced afresh on every display showing it, which
    /// would otherwise keep what it had loaded. Called once for each replaced id, in turn, once
    /// the library has been rescanned; a failure is the caller's to log.
    @ObservationIgnored var reloadReplaced: (@MainActor (String) async -> Void)?
    /// Runs after an import finishes rescanning the library, receiving the newly imported and
    /// replaced wallpaper IDs (e.g. to schedule low-priority background compatibility pre-checks).
    @ObservationIgnored var onImported: (@MainActor ([String]) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var linkedWaiter: CheckedContinuation<WallpaperImportService.Report, Error>?
    /// The files are in and the import is only rescanning and reloading, on the bridge.
    @ObservationIgnored private var isSettling = false
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private let importer: WallpaperImportService
    @ObservationIgnored private let library: URL

    init(importer: WallpaperImportService = WallpaperImportService(), library: URL = ClientPaths.libraryURL) {
        self.importer = importer
        self.library = library
    }

    /// Starts importing `sources`. Throws when an import is already running; an empty list
    /// starts nothing.
    func start(_ sources: [URL], duplicates: WallpaperImportService.DuplicatePolicy) throws {
        try start(sources, duplicates: duplicates, linked: nil)
    }

    private func start(_ sources: [URL], duplicates: WallpaperImportService.DuplicatePolicy,
                       linked: WallpaperImportService.LinkedImport?) throws {
        guard task == nil else { throw Busy() }
        guard !sources.isEmpty else { return }
        isBusy = true
        failure = nil
        report = nil
        hasUnseenReport = false
        awaitingRefresh = false
        status = String(localized: "Preparing import…")
        task = Task {
            await run(sources, duplicates: duplicates, linked: linked)
        }
    }

    /// Imports `sources` as `start` does, shown in the panel like any import, and answers its
    /// report once the library has been rescanned: what a linked folder imports with. Throws when
    /// an import is already running or this one could not copy its files. A rescan that failed
    /// afterwards still answers the report, since the files it lists are in the library; the
    /// failure shows as for any import.
    func importAndWait(_ sources: [URL], linked: WallpaperImportService.LinkedImport) async throws
        -> WallpaperImportService.Report {
        guard !sources.isEmpty else { return WallpaperImportService.Report() }
        return try await withCheckedThrowingContinuation { waiter in
            do {
                try start(sources, duplicates: .replaceChanged, linked: linked)
                linkedWaiter = waiter
            } catch {
                waiter.resume(throwing: error)
            }
        }
    }

    func cancel() {
        guard let task else { return }
        task.cancel()
        status = String(localized: "Cancelling…")
    }

    /// Stops the import and waits until it has left nothing half done in the library. The
    /// rescan and the reloads that follow are not waited for: they run on the bridge, a reload
    /// can last as long as a scene takes to load, and a quit only has a shared budget for all of
    /// its stages. None that has not begun is started, because the app is exiting and the next
    /// launch scans the library and loads what the displays show afresh.
    func shutdown() async {
        isShuttingDown = true
        if isSettling, let report {
            linkedWaiter?.resume(returning: report)
            linkedWaiter = nil
            return
        }
        guard let running = task else { return }
        running.cancel()
        _ = await running.value
    }

    func dismissFailure() { failure = nil }

    func markReportSeen() {
        if !isBusy { hasUnseenReport = false }
    }

    /// Retry only the scan, without copying files again or reopening the picker.
    func retryRefresh() {
        guard task == nil, !isShuttingDown, awaitingRefresh, let report else { return }
        isBusy = true
        failure = nil
        hasUnseenReport = false
        status = String(localized: "Refreshing your library…")
        task = Task {
            defer {
                task = nil
                isSettling = false
                isBusy = false
                hasUnseenReport = true
            }
            do {
                try await settle(report)
                awaitingRefresh = false
                status = completionStatus(report)
            } catch {
                failure = error.localizedDescription
                status = String(localized: "Import could not finish")
            }
        }
    }

    private func run(_ sources: [URL], duplicates: WallpaperImportService.DuplicatePolicy,
                     linked: WallpaperImportService.LinkedImport?) async {
        defer {
            task = nil
            isSettling = false
            isBusy = false
            linkedWaiter = nil
            hasUnseenReport = report != nil
        }
        var copied: WallpaperImportService.Report?
        do {
            let report = try await importer.importItems(sources, into: library, duplicates: duplicates, linked: linked) {
                [weak self] status in
                guard let self else { return }
                await MainActor.run { self.status = status }
            }
            copied = report
            self.report = report
            if !isShuttingDown { try await settle(report) }
            status = completionStatus(report)
            linkedWaiter?.resume(returning: report)
        } catch {
            failure = error.localizedDescription
            awaitingRefresh = copied != nil
            if copied == nil {
                // A library or staging error can occur before the first candidate.
                // Keep a result even if the panel is closed or its banner dismissed.
                var failed = WallpaperImportService.Report()
                for source in sources { failed.recordFailure(error, source: source.lastPathComponent) }
                report = failed
            }
            status = String(localized: "Import could not finish")
            linkedWaiter?.resume(with: copied.map { .success($0) } ?? .failure(error))
        }
    }

    private func completionStatus(_ report: WallpaperImportService.Report) -> String {
        if report.cancelled { return String(localized: "Import cancelled") }
        if !report.failures.isEmpty || !report.changedSources.isEmpty {
            return String(localized: "Import could not finish")
        }
        return String(localized: "Import complete")
    }

    /// Brings the rest of the app up to date with the files an import put in place: rescans the
    /// library, then reloads each replaced project on the displays showing it.
    private func settle(_ report: WallpaperImportService.Report) async throws {
        isSettling = true
        if let refreshLibrary {
            // Its own task, so cancelling the import cannot also abandon the rescan that
            // makes what did arrive appear.
            try await Task { @MainActor in try await refreshLibrary() }.value
        }
        if let reloadReplaced {
            for id in report.replacedIDs {
                guard !isShuttingDown else { break }
                // The files are already replaced, so a cancel must not leave a display on the old ones.
                await Task { @MainActor in await reloadReplaced(id) }.value
            }
        }
        if !isShuttingDown, !report.importedIDs.isEmpty {
            onImported?(report.importedIDs)
        }
    }
}
