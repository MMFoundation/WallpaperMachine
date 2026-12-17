import Foundation
import WebKit

/// WebKit requests a movie in byte ranges. This scheme accepts only opaque
/// identifiers minted for this document. No page-supplied path is opened, and
/// loadFileURL's read scope stays at the wallpaper directory.
@MainActor
final class WebAlphaMovieHandler: NSObject, WKURLSchemeHandler, WKScriptMessageHandlerWithReply {
    static let messageName = "wmAlphaMovie"
    static let scheme = "wm-alpha-video"
    private var sources: [String: WebAlphaSource] = [:]
    private struct Player: Hashable {
        let clip: String
        let instance: String
    }

    // A video can seek or loop long after its last range request. Its copy
    // must stay in use until that element changes sources or goes away.
    private var playing: [Player: WebAlphaMovieFile] = [:]
    private var preparing: [Player: Task<WebAlphaMovieFile?, Never>] = [:]
    private var transfers: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let cache: WebAlphaMovieCache
    private let preparationTimeout: Duration
    private var documentGeneration: UInt64 = 0
    private(set) var script: WKUserScript?

    init(cache: WebAlphaMovieCache = .shared, preparationTimeout: Duration = .seconds(60)) {
        self.cache = cache
        self.preparationTimeout = preparationTimeout
    }

    func configure(_ discovered: [WebAlphaSource]) {
        reset()
        guard !discovered.isEmpty else { return }
        var pairs: [[String]] = []
        for source in discovered {
            let token = source.token
            sources[token] = source
            let route = "\(Self.scheme)://clip/\(token)"
            pairs.append([source.documentURL.absoluteString, route])
            if source.url != source.documentURL { pairs.append([source.url.absoluteString, route]) }
        }
        script = WebAlphaMovieScript.make(pairs: pairs)
    }

    func endDocument() {
        documentGeneration += 1
        for task in preparing.values { task.cancel() }
        preparing.removeAll()
        playing.removeAll()
        for task in transfers.values { task.cancel() }
        transfers.removeAll()
    }

    func reset() {
        endDocument()
        sources.removeAll()
        script = nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let parts = message.body as? [String] else {
            replyHandler(false, nil)
            return
        }
        Task { [weak self, documentGeneration] in
            // Navigation may have committed between delivery and this task.
            guard let self, self.documentGeneration == documentGeneration else {
                replyHandler(false, nil)
                return
            }
            let ready = await self.handle(parts)
            replyHandler(ready, nil)
        }
    }

    func handle(_ parts: [String]) async -> Bool {
        guard parts.count == 3, let source = sources[parts[1]], parts[2].utf8.count <= 24 else { return false }
        let player = Player(clip: parts[1], instance: parts[2])
        if parts[0] == "release" {
            preparing.removeValue(forKey: player)?.cancel()
            playing.removeValue(forKey: player)
            return true
        }
        guard parts[0] == "prepare", preparing[player] == nil, playing[player] == nil,
              preparing.count + playing.count < 128 else { return false }
        let task = Task { [cache, preparationTimeout] in
            await WebAlphaMovieDeadline.wait(for: preparationTimeout) {
                try? await cache.movie(for: source)
            }
        }
        preparing[player] = task
        let result = await task.value
        guard preparing[player] == task else { return false }
        preparing[player] = nil
        guard let file = result else { return false }
        playing[player] = file
        return true
    }

    func webView(_ webView: WKWebView, start job: any WKURLSchemeTask) {
        guard let url = job.request.url, url.scheme == Self.scheme, url.host == "clip",
              url.path == "/" + url.lastPathComponent,
              let file = playing.first(where: { $0.key.clip == url.lastPathComponent })?.value,
              job.request.httpMethod == "GET" || job.request.httpMethod == "HEAD" else {
            job.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let id = ObjectIdentifier(job)
        transfers[id] = Task { [weak self] in
            defer { self?.transfers[id] = nil }
            do {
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

    private static func movieResponse(
        _ url: URL, span: Range<Int>, length: Int, partial: Bool
    ) throws -> HTTPURLResponse {
        var headers = [
            "Content-Type": "video/quicktime", "Accept-Ranges": "bytes",
            "Content-Length": String(span.count), "Access-Control-Allow-Origin": "null"
        ]
        if partial {
            headers["Content-Range"] = "bytes \(span.lowerBound)-\(span.upperBound - 1)/\(length)"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: partial ? 206 : 200,
            httpVersion: "HTTP/1.1", headerFields: headers) else { throw URLError(.badServerResponse) }
        return response
    }

    private static func send(_ file: WebAlphaMovieFile, for job: any WKURLSchemeTask, url: URL) async throws {
        try Task.checkCancellation()
        let range = job.request.value(forHTTPHeaderField: "Range")
        guard let span = self.range(range, length: file.length) else { throw URLError(.badServerResponse) }
        let response = try movieResponse(url, span: span, length: file.length, partial: range != nil)
        let head = job.request.httpMethod == "HEAD"
        if head { job.didReceive(response) }
        var offset = span.lowerBound
        while !head && offset < span.upperBound {
            try Task.checkCancellation()
            let end = min(offset + 512 * 1024, span.upperBound)
            let bytes = try await file.read(offset..<end)
            try Task.checkCancellation()
            if offset == span.lowerBound {
                job.didReceive(response)
                try Task.checkCancellation()
            }
            job.didReceive(bytes)
            offset = end
        }
        try Task.checkCancellation()
        job.didFinish()
    }
}
