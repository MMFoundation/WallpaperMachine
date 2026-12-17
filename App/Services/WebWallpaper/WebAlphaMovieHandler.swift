import Foundation
import WebKit

/// WebKit requests a movie in byte ranges. This scheme accepts only opaque
/// identifiers minted for this document. No page-supplied path is opened, and
/// loadFileURL's read scope stays at the wallpaper directory.
@MainActor
final class WebAlphaMovieHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "wm-alpha-video"
    private var sources: [String: WebAlphaSource] = [:]
    private var files: [String: WebAlphaMovieFile] = [:]
    private var transfers: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let cache: WebAlphaMovieCache
    private(set) var script: WKUserScript?

    init(cache: WebAlphaMovieCache = .shared) {
        self.cache = cache
    }

    func configure(_ discovered: [WebAlphaSource]) {
        reset()
        guard !discovered.isEmpty else { return }
        var pairs: [[String]] = []
        for source in discovered {
            let token = UUID().uuidString + ".mov"
            sources[token] = source
            let route = "\(Self.scheme)://clip/\(token)"
            pairs.append([source.documentURL.absoluteString, route])
            if source.url != source.documentURL { pairs.append([source.url.absoluteString, route]) }
        }
        script = WebAlphaMovieScript.make(pairs: pairs)
    }

    func reset() {
        for task in transfers.values { task.cancel() }
        transfers.removeAll()
        sources.removeAll()
        files.removeAll()
        script = nil
    }

    func webView(_ webView: WKWebView, start job: any WKURLSchemeTask) {
        guard let url = job.request.url, url.scheme == Self.scheme, url.host == "clip",
              url.path == "/" + url.lastPathComponent, let source = sources[url.lastPathComponent],
              job.request.httpMethod == "GET" || job.request.httpMethod == "HEAD" else {
            job.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let id = ObjectIdentifier(job)
        transfers[id] = Task { [weak self, cache] in
            defer { self?.transfers[id] = nil }
            do {
                let file: WebAlphaMovieFile
                let key = url.lastPathComponent
                if let opened = self?.files[key] {
                    file = opened
                } else {
                    file = try await cache.movie(for: source)
                    guard let self, !Task.isCancelled else { return }
                    if files.count >= 4 { files.removeAll() }
                    files[key] = file
                }
                try await Self.send(file, for: job, url: url)
            } catch {
                if !Task.isCancelled { job.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop job: any WKURLSchemeTask) {
        transfers.removeValue(forKey: ObjectIdentifier(job))?.cancel()
    }

    /// A single HTTP byte range, inclusive at both ends on the wire.
    nonisolated static func range(_ header: String?, length: Int) -> Range<Int>? {
        guard length > 0 else { return nil }
        guard let header else { return 0..<length }
        guard header.hasPrefix("bytes=") else { return nil }
        let halves = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        if halves[0].isEmpty {
            guard let count = Int(halves[1]), count > 0 else { return nil }
            return max(0, length - count)..<length
        }
        guard let first = Int(halves[0]), first >= 0, first < length else { return nil }
        if halves[1].isEmpty { return first..<length }
        guard let last = Int(halves[1]), last >= first else { return nil }
        return first..<(min(last, length - 1) + 1)
    }

    private static func send(_ file: WebAlphaMovieFile, for job: any WKURLSchemeTask, url: URL) async throws {
        try Task.checkCancellation()
        let range = job.request.value(forHTTPHeaderField: "Range")
        guard let span = self.range(range, length: file.length) else { throw URLError(.badServerResponse) }
        var headers = [
            "Content-Type": "video/quicktime", "Accept-Ranges": "bytes",
            "Content-Length": String(span.count), "Access-Control-Allow-Origin": "null"
        ]
        if range != nil {
            headers["Content-Range"] = "bytes \(span.lowerBound)-\(span.upperBound - 1)/\(file.length)"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: range == nil ? 200 : 206,
            httpVersion: "HTTP/1.1", headerFields: headers) else { throw URLError(.badServerResponse) }
        let head = job.request.httpMethod == "HEAD"
        job.didReceive(response)
        var offset = span.lowerBound
        while !head && offset < span.upperBound {
            try Task.checkCancellation()
            let end = min(offset + 512 * 1024, span.upperBound)
            let bytes = try await file.read(offset..<end)
            try Task.checkCancellation()
            job.didReceive(bytes)
            offset = end
        }
        try Task.checkCancellation()
        job.didFinish()
    }
}
