import Foundation

/// Signs in to Steam with a QR code that the person scans and approves in the Steam mobile
/// app, through Steam's own authentication service: no password ever reaches the app.
struct SteamQRSignIn: Sendable {
    /// One QR sign-in attempt. Steam may replace the URL while it waits; show the newest one.
    struct Challenge: Sendable, Equatable {
        fileprivate(set) var clientID: UInt64
        let requestID: Data
        fileprivate(set) var url: String
        let pollInterval: Duration
    }

    enum Progress: Sendable, Equatable {
        /// Nobody has approved yet; `scanned` once the phone has opened the code.
        case waiting(scanned: Bool)
        /// Steam replaced the code; show the new challenge's URL.
        case renewed(Challenge)
        case approved(SteamRefreshToken)
    }

    /// A short-lived Steam web access token minted from a long-lived refresh token, with a rotated
    /// refresh token when Steam extended it.
    struct WebAccessToken: Sendable, Equatable {
        let accessToken: String
        let renewedRefreshToken: SteamRefreshToken?
    }

    /// `k_EAuthTokenPlatformType_SteamClient`: the only kind of token a connection manager
    /// accepts, which downloads need.
    static let steamClientPlatform: UInt64 = 1
    /// `k_ETokenRenewalType_Allow`: lets Steam extend the refresh token when minting an access token.
    static let allowTokenRenewal: UInt64 = 1
    static let service = "IAuthenticationService"

    private let api: any SteamWebAPI

    init(api: any SteamWebAPI = URLSessionSteamWebAPI()) {
        self.api = api
    }

    /// `deviceName` is what the person later sees under Steam's authorized devices.
    func begin(deviceName: String) async throws -> Challenge {
        var request = SteamProto.Writer()
        request.string(1, deviceName)
        request.varint(2, Self.steamClientPlatform)
        let response = try await api.call(Self.service, "BeginAuthSessionViaQR", request: request.data)
        guard let clientID = response.varint(1), let url = response.string(2), let requestID = response.bytes(3) else {
            throw SteamProto.DecodingError(reason: "BeginAuthSessionViaQR without a challenge")
        }
        let interval = Double(response.float(4) ?? 5)
        return Challenge(clientID: clientID, requestID: requestID, url: url,
                         pollInterval: .milliseconds(Int((min(max(interval, 1), 30) * 1000).rounded())))
    }

    /// Asks once whether the challenge was approved. Call it every `pollInterval`; Steam
    /// answers an expired or cancelled challenge with an error.
    func poll(_ challenge: Challenge) async throws -> Progress {
        var request = SteamProto.Writer()
        request.varint(1, challenge.clientID)
        request.bytes(2, challenge.requestID)
        let response = try await api.call(Self.service, "PollAuthSessionStatus", request: request.data)
        if let token = response.string(3), !token.isEmpty {
            return .approved(try SteamRefreshToken(
                token, accountName: response.string(6) ?? "", initialAccessToken: response.string(4)))
        }
        if let url = response.string(2), !url.isEmpty {
            var renewed = challenge
            renewed.clientID = response.varint(1) ?? challenge.clientID
            renewed.url = url
            return .renewed(renewed)
        }
        return .waiting(scanned: response.bool(5) ?? false)
    }

    /// Trades a `SteamRefreshToken` carrying the `"web"` audience for a fresh ~24-hour
    /// `steamLoginSecure` access token via `IAuthenticationService/GenerateAccessTokenForApp`.
    func generateWebAccessToken(using token: SteamRefreshToken) async throws -> WebAccessToken {
        guard token.audiences.contains("web") else {
            throw SteamRefreshToken.Invalid(reason: "not issued for Steam web")
        }
        var request = SteamProto.Writer()
        request.string(1, token.value)
        request.fixed64(2, token.steamID)
        request.varint(3, Self.allowTokenRenewal)
        let response = try await api.call(Self.service, "GenerateAccessTokenForApp", request: request.data)
        guard let access = response.string(1), !access.isEmpty else {
            throw SteamProto.DecodingError(reason: "GenerateAccessTokenForApp without an access token")
        }
        let rotated: SteamRefreshToken? = if let next = response.string(2), !next.isEmpty {
            try? SteamRefreshToken(next, accountName: token.accountName)
        } else {
            nil
        }
        return WebAccessToken(accessToken: access, renewedRefreshToken: rotated)
    }
}
