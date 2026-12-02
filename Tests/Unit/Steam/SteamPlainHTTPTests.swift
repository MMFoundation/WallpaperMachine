import Network
import os
import XCTest
@testable import WallpaperMachine

/// Plain HTTP against a server on this Mac's loopback: reading a response however its body
/// ends, following a plain server's redirects, and giving up at once on a server that fails
/// or a download that is cancelled.
final class SteamPlainHTTPTests: XCTestCase {
    func testAResponseIsReadHoweverItsBodyEnds() throws {
        let complete: [(name: String, bytes: String, atEnd: Bool)] = [
            ("a stated length", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false),
            ("more than the stated length", "HTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\nhello, world", false),
            ("chunks", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nhel\r\n2;x=1\r\nlo\r\n0\r\nExpires: 0\r\n\r\n", false),
            ("the end of the connection", "HTTP/1.0 200 OK\r\n\r\nhello", true),
        ]
        for row in complete {
            let response = try SteamPlainHTTP.response(in: Data(row.bytes.utf8), atEnd: row.atEnd)
            XCTAssertEqual(response?.status, 200, row.name)
            XCTAssertEqual(response?.body, Data("hello".utf8), row.name)
        }
        let arriving = [
            "HTTP/1.1 200 OK\r\nContent-Le",
            "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nhel\r\n",
            "HTTP/1.0 200 OK\r\n\r\nhel",
        ]
        for bytes in arriving {
            XCTAssertNil(try SteamPlainHTTP.response(in: Data(bytes.utf8), atEnd: false), bytes)
        }
        // The same bytes are a failure once the server has closed the connection, as is anything
        // that is not HTTP; a body that states no length is the one that ends there.
        for bytes in arriving.dropLast() + ["SSH-2.0-OpenSSH_9.9\r\n\r\n", "HTTP/1.1 OK\r\n\r\n"] {
            XCTAssertThrowsError(try SteamPlainHTTP.response(in: Data(bytes.utf8), atEnd: true), bytes)
        }
    }

    func testARefusalKeepsItsStatusAndHeaderFields() throws {
        let bytes = "HTTP/1.1 403 Forbidden\r\nX-Block-Reason:  no-authkey \r\nContent-Length: 0\r\n\r\n"
        let response = try XCTUnwrap(try SteamPlainHTTP.response(in: Data(bytes.utf8), atEnd: false))
        XCTAssertEqual(response.status, 403)
        XCTAssertEqual(response.headers["x-block-reason"], "no-authkey")
        XCTAssertEqual(response.body, Data())
    }

    /// A server may send interim responses, such as `103 Early Hints`, ahead of its answer (RFC
    /// 9110, section 15.2). Each is a head alone, and the answer is what follows them.
    func testInterimResponsesAheadOfAnAnswerAreSkipped() throws {
        let hints = "HTTP/1.1 103 Early Hints\r\nLink: </style.css>; rel=preload\r\n\r\n"
        let answer = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
        let response = try SteamPlainHTTP.response(in: Data((hints + answer).utf8), atEnd: false)
        XCTAssertEqual(response?.status, 200)
        XCTAssertEqual(response?.headers, ["content-length": "5"])
        XCTAssertEqual(response?.body, Data("hello".utf8))

        // The answer may still be on its way when the interim response is here, and it is
        // missing if the connection ends there.
        let arriving = [hints, hints + "HTTP/1.1 200 OK\r\nContent-Le", hints + "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel"]
        for bytes in arriving {
            XCTAssertNil(try SteamPlainHTTP.response(in: Data(bytes.utf8), atEnd: false), bytes)
            XCTAssertThrowsError(try SteamPlainHTTP.response(in: Data(bytes.utf8), atEnd: true), bytes)
        }

        // As many as the limit are skipped, and one more is no response.
        let most = String(repeating: "HTTP/1.1 100 Continue\r\n\r\n", count: SteamPlainHTTP.interimLimit)
        XCTAssertEqual(try SteamPlainHTTP.response(in: Data((most + answer).utf8), atEnd: false)?.status, 200)
        XCTAssertThrowsError(try SteamPlainHTTP.response(in: Data((hints + most + answer).utf8), atEnd: false)) {
            XCTAssertEqual(($0 as? URLError)?.code, .badServerResponse)
        }

        // 101 is no interim response: the server leaves HTTP with it, so it is the answer.
        let switching = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: h2c\r\nContent-Length: 0\r\n\r\n"
        XCTAssertEqual(try SteamPlainHTTP.response(in: Data((switching + answer).utf8), atEnd: false)?.status, 101)
    }

    func testAPlainServerDeliversWhatWasAskedOfIt() async throws {
        let server = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello") }
        defer { server.stop() }

        let data = try await URLSessionSteamContentFetcher().fetch(server.url("depot/431960/chunk/ab?key=1-0-0-ff"))

        XCTAssertEqual(data, Data("hello".utf8))
        let head = try XCTUnwrap(server.requests.first)
        XCTAssertTrue(head.hasPrefix("GET /depot/431960/chunk/ab?key=1-0-0-ff HTTP/1.1\r\n"), head)
        XCTAssertTrue(head.contains("\r\nHost: 127.0.0.1:\(server.port)\r\n"), head)
    }

    /// An interim response and the answer behind it need not arrive together.
    func testAnAnswerThatFollowsAnInterimResponseIsDelivered() async throws {
        let pieces = ["HTTP/1.1 103 Early Hints\r\nLink: </style.css>; rel=preload\r\n\r\n",
                      "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]
        let server = try LoopbackHTTPServer { _ in .pieces(pieces, every: 0.3) }
        defer { server.stop() }

        let data = try await URLSessionSteamContentFetcher().fetch(server.url("depot/431960/chunk/ab"))

        XCTAssertEqual(data, Data("hello".utf8))
    }

    /// A `Location` without a host names the same server, and counts when it names the request's
    /// path.
    func testAPlainServersRedirectIsFollowed() async throws {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let server = try LoopbackHTTPServer { _ in
            asked.withLock { $0 += 1; return $0 } == 1
                ? .answer("HTTP/1.1 302 Found\r\nLocation: /depot/431960/chunk/ab\r\nContent-Length: 0\r\n\r\n")
                : .answer("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n")
        }
        defer { server.stop() }

        let data = try await URLSessionSteamContentFetcher().fetch(server.url("depot/431960/chunk/ab"))

        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(server.requests.count, 2)
    }

    /// Steam's partner CDNs in mainland China answer a request with a redirect to an edge node
    /// on another host, so a plain server's redirect is followed there with the request as it was.
    func testAPlainServersRedirectToAnotherServerIsFollowed() async throws {
        let edge = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nedge") }
        defer { edge.stop() }
        let listed = try LoopbackHTTPServer { [there = edge.url("depot/431960/chunk/ab?key=1-0-0-ff")] _ in
            .answer("HTTP/1.1 302 Found\r\nLocation: \(there.absoluteString)\r\nContent-Length: 0\r\n\r\n")
        }
        defer { listed.stop() }

        let data = try await URLSessionSteamContentFetcher().fetch(listed.url("depot/431960/chunk/ab?key=1-0-0-ff"))

        XCTAssertEqual(data, Data("edge".utf8))
        XCTAssertEqual(listed.requests.count, 1)
        let head = try XCTUnwrap(edge.requests.first)
        XCTAssertTrue(head.hasPrefix("GET /depot/431960/chunk/ab?key=1-0-0-ff HTTP/1.1\r\n"), head)
        XCTAssertTrue(head.contains("\r\nHost: 127.0.0.1:\(edge.port)\r\n"), head)
    }

    /// The edge node is the one that refuses a request without a CDN token. Its 403 has to come
    /// out as a 403: that is what makes `SteamContentClient` ask Steam for the listed server's
    /// token and try again.
    func testARefusalAfterARedirectIsReportedWithItsStatus() async throws {
        let edge = try LoopbackHTTPServer { _ in
            .answer("HTTP/1.1 403 Forbidden\r\nX-block-reason: no-authkey\r\nContent-Length: 0\r\n\r\n")
        }
        defer { edge.stop() }
        let listed = try LoopbackHTTPServer { [there = edge.url("depot/431960/manifest/1/5/0")] _ in
            .answer("HTTP/1.1 302 Found\r\nLocation: \(there.absoluteString)\r\nContent-Length: 0\r\n\r\n")
        }
        defer { listed.stop() }
        do {
            _ = try await URLSessionSteamContentFetcher().fetch(listed.url("depot/431960/manifest/1/5/0"))
            XCTFail("expected the edge node's refusal")
        } catch SteamContentClient.Failure.http(status: 403, url: _) {
            XCTAssertEqual(edge.requests.count, 1)
        }
    }

    /// A redirect may name another host and port and nothing else. Whoever answers for a plain
    /// server could otherwise have the app send a request of their choosing to an address of their
    /// choosing, one inside the person's network included.
    func testARedirectThatChangesMoreThanTheHostIsNotFollowed() async throws {
        let other = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nother") }
        defer { other.stop() }
        let rows: [(name: String, asked: String, location: String)] = [
            ("another path", "depot/431960/chunk/ab", other.url("admin/restart").absoluteString),
            ("another query", "depot/431960/chunk/ab?token=1", other.url("depot/431960/chunk/ab?token=2").absoluteString),
            ("an added query", "depot/431960/chunk/ab", other.url("depot/431960/chunk/ab?do=1").absoluteString),
            ("a dropped query", "depot/431960/chunk/ab?token=1", other.url("depot/431960/chunk/ab").absoluteString),
            ("HTTPS", "depot/431960/chunk/ab?token=1", "https://127.0.0.1:\(other.port)/depot/431960/chunk/ab?token=1"),
        ]
        for row in rows {
            let listed = try LoopbackHTTPServer { [location = row.location] _ in
                .answer("HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n")
            }
            defer { listed.stop() }
            let url = listed.url(row.asked)
            do {
                _ = try await URLSessionSteamContentFetcher().fetch(url)
                XCTFail("the redirect to \(row.name) was followed")
            } catch {
                XCTAssertEqual(error as? SteamContentClient.Failure, .http(status: 302, url: url), "\(row.name): \(error)")
            }
        }
        XCTAssertEqual(other.requests.count, 0, "the address the redirects named was asked for something")
    }

    /// Nor may it leave HTTP: with the request's own path it must still not point the app at a
    /// file on this Mac.
    func testARedirectToAnythingButHTTPIsRefused() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "SteamPlainHTTP-\(UUID().uuidString).txt")
        try Data("on this Mac".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try LoopbackHTTPServer { [location = file.absoluteString] _ in
            .answer("HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n")
        }
        defer { server.stop() }
        let url = server.url(String(file.path(percentEncoded: true).dropFirst()))
        do {
            let data = try await URLSessionSteamContentFetcher().fetch(url)
            XCTFail("the redirect was followed to \(data.count) bytes")
        } catch {
            XCTAssertEqual(error as? SteamContentClient.Failure, .http(status: 302, url: url), "\(error)")
        }
        XCTAssertEqual(server.requests.count, 1)
    }

    func testRedirectsThatNeverEndStopAtALimit() async throws {
        let server = try LoopbackHTTPServer { _ in
            .answer("HTTP/1.1 302 Found\r\nLocation: /depot/431960/chunk/ab\r\nContent-Length: 0\r\n\r\n")
        }
        defer { server.stop() }
        do {
            _ = try await URLSessionSteamContentFetcher().fetch(server.url("depot/431960/chunk/ab"))
            XCTFail("expected the redirects to be given up on")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects)
        }
        XCTAssertEqual(server.requests.count, URLSessionSteamContentFetcher.redirectLimit + 1)
    }

    func testAPlainServersRefusalIsReportedWithItsStatus() async throws {
        let server = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 403 Forbidden\r\nContent-Length: 9\r\n\r\nForbidden") }
        defer { server.stop() }
        let url = server.url("depot/431960/chunk/ab")
        do {
            _ = try await URLSessionSteamContentFetcher().fetch(url)
            XCTFail("expected the refusal")
        } catch {
            XCTAssertEqual(error as? SteamContentClient.Failure, .http(status: 403, url: url))
        }
    }

    func testABodyCutShortIsAFailureNotAShortBody() async throws {
        let server = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc") }
        defer { server.stop() }
        do {
            _ = try await SteamPlainHTTP().get(server.url("depot/431960/chunk/ab"))
            XCTFail("expected the cut connection to fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
    }

    func testAServerThatGoesSilentIsGivenUpOn() async throws {
        let server = try LoopbackHTTPServer { _ in .silence }
        defer { server.stop() }
        do {
            _ = try await SteamPlainHTTP(idleTimeout: .milliseconds(200)).get(server.url("depot/431960/chunk/ab"))
            XCTFail("expected the timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    /// The idle timeout limits the server's silence, not the time its whole answer takes: every
    /// arrival starts it over.
    func testAnAnswerThatKeepsArrivingOutlastsTheIdleTimeout() async throws {
        let pieces = ["HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n", "ab", "cd", "ef", "gh"]
        let server = try LoopbackHTTPServer { _ in .pieces(pieces, every: 0.3) }
        defer { server.stop() }

        let response = try await SteamPlainHTTP(idleTimeout: .seconds(1)).get(server.url("depot/431960/chunk/ab"))

        XCTAssertEqual(response.body, Data("abcdefgh".utf8))
    }

    /// An exchange holds the whole response it read, so it has to go once its request is
    /// answered. One kept until its idle timeout would have a download hold a minute's worth of
    /// everything it fetched.
    func testAnAnsweredRequestIsLetGoOfLongBeforeItsIdleTimeout() async throws {
        let server = try LoopbackHTTPServer { _ in .answer("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello") }
        defer { server.stop() }
        weak var exchange: SteamPlainHTTP.Exchange?
        do {
            let port = try XCTUnwrap(NWEndpoint.Port(rawValue: server.port))
            let started = SteamPlainHTTP.Exchange(connection: NWConnection(host: "127.0.0.1", port: port, using: .tcp),
                                                  request: SteamPlainHTTP.request(for: server.url("depot/431960/chunk/ab")),
                                                  idleTimeout: .seconds(60))
            exchange = started
            let response = try await withCheckedThrowingContinuation { started.start($0) }
            XCTAssertEqual(response.body, Data("hello".utf8))
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while exchange != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(exchange, "the answered exchange, and the response it read, are still held")
    }

    func testAPortNobodyListensOnFailsWithoutWaiting() async throws {
        let server = try LoopbackHTTPServer { _ in .silence }
        let url = server.url("depot/431960/chunk/ab")
        server.stop()
        do {
            _ = try await SteamPlainHTTP().get(url)
            XCTFail("expected the refused connection")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
    }

    func testCancellingStopsWaitingForTheServer() async throws {
        let server = try LoopbackHTTPServer { _ in .silence }
        defer { server.stop() }
        let url = server.url("depot/431960/chunk/ab")
        let started = ContinuousClock.now
        let request = Task { try await SteamPlainHTTP().get(url) }
        while server.requests.isEmpty, ContinuousClock.now - started < .seconds(10) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(server.requests.count, 1)

        request.cancel()

        switch await request.result {
        case .success: XCTFail("a cancelled request has no answer")
        case .failure(let error): XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20), "the minute's timeout was not waited for")
    }
}

/// A server on this Mac's loopback that reads one request per connection and answers it as
/// `respond` says.
private final class LoopbackHTTPServer: @unchecked Sendable {
    enum Reply {
        /// Sends the bytes and closes the connection.
        case answer(String)
        /// Sends the pieces one at a time, that many seconds apart, and closes the connection.
        case pieces([String], every: TimeInterval)
        /// Says nothing and keeps the connection open until the server stops.
        case silence
    }

    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private var heads: [String] = []
    private var silent: [Int32] = []
    private var stopping = false

    init(respond: @escaping @Sendable (_ head: String) -> Reply) throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard listening else {
            close(descriptor)
            throw POSIXError(.EADDRNOTAVAIL)
        }
        listener = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in serve(respond) }
    }

    /// The head of every request received, in order.
    var requests: [String] { lock.withLock { heads } }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(path)")! }

    /// Returns once the port is closed.
    func stop() {
        let alreadyStopping = lock.withLock { () -> Bool in
            defer { stopping = true }
            return stopping
        }
        guard !alreadyStopping else { return }
        finished.wait()
    }

    private func serve(_ respond: @Sendable (String) -> Reply) {
        while !lock.withLock({ stopping }) {
            var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, 20) > 0 else { continue }
            let peer = accept(listener, nil, nil)
            guard peer >= 0 else { continue }
            var on: Int32 = 1
            setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var head = Data()
            var bytes = [UInt8](repeating: 0, count: 2048)
            while head.range(of: Data("\r\n\r\n".utf8)) == nil {
                let count = recv(peer, &bytes, bytes.count, 0)
                guard count > 0 else { break }
                head.append(contentsOf: bytes[..<count])
            }
            let text = String(decoding: head, as: UTF8.self)
            lock.withLock { heads.append(text) }
            switch respond(text) {
            case .answer(let answer): deliver([answer], every: 0, to: peer)
            case .pieces(let pieces, let interval): deliver(pieces, every: interval, to: peer)
            case .silence: lock.withLock { silent.append(peer) }
            }
        }
        for peer in lock.withLock({ silent }) { close(peer) }
        close(listener)
        finished.signal()
    }

    /// Sends the pieces one at a time, `interval` seconds apart, and closes the connection.
    private func deliver(_ pieces: [String], every interval: TimeInterval, to peer: Int32) {
        for (index, piece) in pieces.enumerated() {
            if index > 0 { Thread.sleep(forTimeInterval: interval) }
            let data = Array(piece.utf8)
            _ = send(peer, data, data.count, 0)
        }
        close(peer)
    }
}
