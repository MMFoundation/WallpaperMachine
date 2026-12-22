import XCTest
@testable import WallpaperMachine

/// QR sign-in over Steam's authentication WebAPI, with Steam replaced by `FakeSteamWebAPI`.
final class SteamQRSignInTests: XCTestCase {
    private func challengeReply(clientID: UInt64 = 7, url: String = "https://s.team/q/1/7") -> SteamProto.Writer {
        var reply = SteamProto.Writer()
        reply.varint(1, clientID)
        reply.string(2, url)
        reply.bytes(3, Data([1, 2, 3, 4]))
        reply.fixed32(4, Float(5).bitPattern)
        return reply
    }

    func testBeginAsksForASteamClientTokenAndReturnsTheCode() async throws {
        let api = FakeSteamWebAPI()
        api.reply("BeginAuthSessionViaQR", challengeReply())
        let challenge = try await SteamQRSignIn(api: api).begin(deviceName: "Test Mac")

        XCTAssertEqual(challenge.url, "https://s.team/q/1/7")
        XCTAssertEqual(challenge.pollInterval, .seconds(5))
        let request = try XCTUnwrap(api.calls.first?.request)
        XCTAssertEqual(request.string(1), "Test Mac")
        XCTAssertEqual(request.varint(2), SteamQRSignIn.steamClientPlatform)
    }

    func testPollReportsScanRenewalAndApprovalInTurn() async throws {
        let api = FakeSteamWebAPI()
        api.reply("BeginAuthSessionViaQR", challengeReply())
        var scanned = SteamProto.Writer()
        scanned.bool(5, true)
        api.reply("PollAuthSessionStatus", SteamProto.Writer())
        api.reply("PollAuthSessionStatus", scanned)
        var renewed = SteamProto.Writer()
        renewed.varint(1, 8)
        renewed.string(2, "https://s.team/q/1/8")
        api.reply("PollAuthSessionStatus", renewed)
        var approved = SteamProto.Writer()
        approved.string(3, SteamTestToken.jwt(steamID: 76_561_198_000_000_042))
        approved.string(6, "someone")
        api.reply("PollAuthSessionStatus", approved)

        let signIn = SteamQRSignIn(api: api)
        var challenge = try await signIn.begin(deviceName: "Test Mac")
        let first = try await signIn.poll(challenge)
        XCTAssertEqual(first, .waiting(scanned: false))
        let second = try await signIn.poll(challenge)
        XCTAssertEqual(second, .waiting(scanned: true))
        guard case .renewed(let next) = try await signIn.poll(challenge) else { return XCTFail("expected a new code") }
        XCTAssertEqual(next.url, "https://s.team/q/1/8")
        challenge = next
        guard case .approved(let token) = try await signIn.poll(challenge) else { return XCTFail("expected approval") }
        XCTAssertEqual(token.accountName, "someone")
        XCTAssertEqual(token.steamID, 76_561_198_000_000_042)
        // The renewed client id is the one polled after the renewal.
        XCTAssertEqual(api.calls.last?.request.varint(1), 8)
    }

    func testATokenNotIssuedForTheSteamClientIsRefused() async throws {
        let api = FakeSteamWebAPI()
        api.reply("BeginAuthSessionViaQR", challengeReply())
        var approved = SteamProto.Writer()
        approved.string(3, SteamTestToken.jwt(audiences: ["web"]))
        api.reply("PollAuthSessionStatus", approved)
        let signIn = SteamQRSignIn(api: api)
        let challenge = try await signIn.begin(deviceName: "Test Mac")
        do {
            _ = try await signIn.poll(challenge)
            XCTFail("a web-only token cannot log on to a connection manager")
        } catch is SteamRefreshToken.Invalid {}
    }

    func testAnExpiredChallengeSurfacesSteamsAnswer() async throws {
        let api = FakeSteamWebAPI()
        api.reply("BeginAuthSessionViaQR", challengeReply())
        api.fail("PollAuthSessionStatus", eresult: 9)
        let signIn = SteamQRSignIn(api: api)
        let challenge = try await signIn.begin(deviceName: "Test Mac")
        do {
            _ = try await signIn.poll(challenge)
            XCTFail("expected Steam's refusal")
        } catch let error as SteamWebAPIError {
            XCTAssertEqual(error.eresult, 9)
        }
    }

    func testTokenClaimsAndExpiry() throws {
        let token = try SteamRefreshToken(SteamTestToken.jwt(expires: Date(timeIntervalSince1970: 2_000_000_000)),
                                          accountName: "someone")
        XCTAssertEqual(token.audiences, ["client", "web", "renew", "derive"])
        XCTAssertTrue(token.isExpired(at: Date(timeIntervalSince1970: 2_000_000_000)))
        XCTAssertFalse(token.isExpired(at: Date(timeIntervalSince1970: 1_999_999_999)))
        XCTAssertFalse(token.description.contains(token.value))
        XCTAssertThrowsError(try SteamRefreshToken("not-a-token", accountName: "x"))
    }

    @MainActor
    func testPollCapturesInitialWebAccessTokenAndNativeSessionMintsAndRotatesWebSession() async throws {
        let steamID: UInt64 = 76_561_198_000_000_042
        let api = FakeSteamWebAPI()
        api.reply("BeginAuthSessionViaQR", challengeReply())
        let initialWebJWT = SteamTestToken.jwt(steamID: steamID, audiences: ["web"], expires: Date(timeIntervalSinceNow: 3600))
        var approved = SteamProto.Writer()
        approved.string(3, SteamTestToken.jwt(steamID: steamID))
        approved.string(4, initialWebJWT)
        approved.string(6, "someone")
        api.reply("PollAuthSessionStatus", approved)

        let signIn = SteamQRSignIn(api: api)
        let challenge = try await signIn.begin(deviceName: "Test Mac")
        guard case .approved(let token) = try await signIn.poll(challenge) else {
            return XCTFail("expected approval")
        }
        XCTAssertEqual(token.initialAccessToken, initialWebJWT)

        let nextWebJWT = SteamTestToken.jwt(steamID: steamID, audiences: ["web"], expires: Date(timeIntervalSinceNow: 7200))
        let rotatedRefresh = SteamTestToken.jwt(steamID: steamID, expires: Date(timeIntervalSinceNow: 86_400 * 180))
        var mintedReply = SteamProto.Writer()
        mintedReply.string(1, nextWebJWT)
        mintedReply.string(2, rotatedRefresh)
        api.reply("GenerateAccessTokenForApp", mintedReply)

        let store = MemorySteamTokenStore(token)
        let session = SteamNativeSession(store: store, signIn: signIn)
        await session.restore()
        let webSession = try await session.mintWebSession(personaName: "Someone")
        XCTAssertEqual(webSession.steamID, String(steamID))
        XCTAssertEqual(webSession.cookie, "\(steamID)%7C%7C\(nextWebJWT)")
        XCTAssertEqual(webSession.personaName, "Someone")
        XCTAssertEqual(session.token?.value, rotatedRefresh)
        XCTAssertEqual(store.token?.value, rotatedRefresh)

        let generateCall = try XCTUnwrap(api.calls.last)
        XCTAssertEqual(generateCall.method, "GenerateAccessTokenForApp")
        XCTAssertEqual(generateCall.request.fixed64(2), steamID)
        XCTAssertEqual(generateCall.request.varint(3), SteamQRSignIn.allowTokenRenewal)

        api.fail("GenerateAccessTokenForApp", eresult: 26)
        do {
            _ = try await session.mintWebSession()
            XCTFail("expected revoked token to expire sign-in")
        } catch SteamNativeSession.Failure.signInExpired {}
        XCTAssertFalse(session.isSignedIn)
        XCTAssertNil(store.token)
    }

    @MainActor
    func testWebRenewalCannotReplaceADifferentAccountOrFinishAfterLogout() async throws {
        let api = FakeSteamWebAPI()
        let original = SteamTestToken.token()
        let store = MemorySteamTokenStore(original)
        let session = SteamNativeSession(store: store, signIn: SteamQRSignIn(api: api))
        await session.restore()
        let method = "GenerateAccessTokenForApp"
        var reply = SteamProto.Writer()
        reply.string(1, SteamTestToken.jwt(steamID: original.steamID, audiences: ["web"]))
        reply.string(2, SteamTestToken.jwt(steamID: original.steamID + 1))
        api.reply(method, reply)
        _ = try await session.mintWebSession()
        XCTAssertEqual(store.token?.steamID, original.steamID)
        api.reply(method, reply)
        api.hold(method)
        defer { api.release(method) }
        let pending = Task { try await session.mintWebSession() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !api.isWaiting(method), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(api.isWaiting(method))
        try session.signOut()
        api.release(method)
        do {
            _ = try await pending.value
            XCTFail("The signed-out account must not mint a web session")
        } catch SteamNativeSession.Failure.notSignedIn {}
        XCTAssertNil(store.token)
    }

    @MainActor
    func testTokenRotationSaveFailureKeepsPersistedTokenInMemory() async throws {
        let steamID: UInt64 = 76_561_198_000_000_042
        let original = try SteamRefreshToken(
            SteamTestToken.jwt(steamID: steamID, expires: Date(timeIntervalSinceNow: 86_400 * 90)),
            accountName: "someone")
        let nextWebJWT = SteamTestToken.jwt(
            steamID: steamID, audiences: ["web"], expires: Date(timeIntervalSinceNow: 7200))
        let rotatedRefresh = SteamTestToken.jwt(
            steamID: steamID, expires: Date(timeIntervalSinceNow: 86_400 * 180))

        let api = FakeSteamWebAPI()
        var mintedReply = SteamProto.Writer()
        mintedReply.string(1, nextWebJWT)
        mintedReply.string(2, rotatedRefresh)
        api.reply("GenerateAccessTokenForApp", mintedReply)

        let store = FailingSaveSteamTokenStore(original)
        let session = SteamNativeSession(store: store, signIn: SteamQRSignIn(api: api))
        await session.restore()

        let webSession = try await session.mintWebSession(personaName: "Someone")
        XCTAssertEqual(webSession.cookie, "\(steamID)%7C%7C\(nextWebJWT)")
        XCTAssertEqual(session.token?.value, original.value)
        XCTAssertEqual(store.load()?.value, original.value)
    }
}

private final class FailingSaveSteamTokenStore: SteamClientTokenStoring, @unchecked Sendable {
    private let saved: SteamRefreshToken?
    init(_ token: SteamRefreshToken?) { saved = token }
    func load() -> SteamRefreshToken? { saved }
    func save(_ token: SteamRefreshToken) throws { throw CocoaError(.fileWriteNoPermission) }
    func remove() {}
}
