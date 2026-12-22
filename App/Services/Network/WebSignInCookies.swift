import Foundation

/// What a sign-in window took from the page: the session cookie, and the site's companion cookie
/// when it has one and the page set it.
struct WebSignInCookies: Equatable, Sendable {
    let session: String
    var companion: String?
    /// True when `session` came from a sibling sign-in host (such as `store.steampowered.com`,
    /// which shares `steampowered.com` with `login.steampowered.com` so WebKit keeps the
    /// `steamRefresh_steam` renewal cookie) and must be traded through `companion` for the target
    /// site's own session cookie before use.
    var requiresSessionTransfer = false
}
