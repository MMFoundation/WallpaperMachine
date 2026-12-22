import Foundation

/// Steam Community and QR sign-in lifecycle for `WorkshopStore`: restoring saved sessions,
/// deriving and renewing 24-hour `steamLoginSecure` cookies from a QR `SteamRefreshToken`, and
/// honoring explicit sign-outs.
extension WorkshopStore {
  private static let nativeWebAutoAdoptDisabledKey = "WallpaperMachine.nativeWebAutoAdoptDisabled"

  /// A QR sign-in takes the place of the account form, so requests the queue refused for the
  /// account they named may go again: the prerequisite observer starts them. One the queue
  /// refuses once more stays refused, so nothing retries in a loop.
  func steamQRSignInChanged() {
    guard let nativeSession, nativeSession.isSignedIn else { return }
    clearRefusedDownloadRequests()
    guard let approved = nativeSession.consumeApprovedQRSignIn() else { return }
    // A download sign-in must not undo a browsing sign-out or change a different web account.
    guard !defaults.bool(forKey: Self.nativeWebAutoAdoptDisabledKey),
      steamWebSession == nil || steamWebSession?.steamID == approved.steamID else { return }
    adoptApprovedQRWebCookie(approved.webCookie, steamID: approved.steamID)
  }

  /// Takes back the QR sign-in saved by an earlier launch. The keychain is read off the main thread.
  func restoreSteamQRSignIn() {
    guard let nativeSession, nativeSessionRestore == nil else { return }
    nativeSessionRestore = Task { [weak self] in
      await nativeSession.restore()
      self?.nativeSessionRestore = nil
    }
  }

  /// Takes back the session saved by an earlier launch, once; a sign-in that finished first wins.
  /// The keychain is read off the main thread.
  func restoreSteamWebSession() {
    guard let webSessions, webSessionRestore == nil, steamWebSession == nil else { return }
    webSessionRestore = Task { [weak self] in
      let saved = await Task.detached(priority: .userInitiated) { webSessions.load() }.value
      // A sign-out while the keychain answered cancels this, and its session stays forgotten.
      guard let self, !Task.isCancelled, let saved, self.steamWebSession == nil,
        !self.isSigningInToSteamWeb
      else { return }
      self.steamWebSession = saved
      if self.source.isPersonal { self.search() }
    }
  }

  /// Signs in to Steam Community through Steam's own page, so subscriptions can be read. The
  /// app never sees the password: `obtainCookies` answers the cookies Steam set, or nil when the
  /// window was closed first. The session is saved for later launches; a save that fails (it is
  /// logged) leaves it signed in for this one.
  func signInToSteamWeb(obtainCookies: @MainActor () async -> WebSignInCookies?) async throws {
    guard !isSigningInToSteamWeb else { return }
    isSigningInToSteamWeb = true
    defer { isSigningInToSteamWeb = false }
    let generation = webSignOutGeneration
    guard let cookies = await obtainCookies() else { return }
    let session = try await resolvedWebSignInSession(from: cookies)
    guard generation == webSignOutGeneration else { return }
    defaults.removeObject(forKey: Self.nativeWebAutoAdoptDisabledKey)
    installSteamWebSession(session)
  }

  /// Adopts a Steam Community session minted from the saved QR `SteamRefreshToken` when available,
  /// avoiding a separate web sign-in window.
  @discardableResult
  func adoptNativeWebSessionIfAvailable(clearExplicitSignOut: Bool = false) async throws -> Bool {
    let generation = webSignOutGeneration
    if let webSessionRestore, steamWebSession == nil { await webSessionRestore.value }
    if let nativeSessionRestore { await nativeSessionRestore.value }
    guard generation == webSignOutGeneration, !Task.isCancelled else { throw CancellationError() }
    if let current = steamWebSession, !current.isExpired(at: now()) { return true }
    guard let account = nativeSession?.token?.steamID,
      canDeriveWebSessionFromNative(for: String(account)) != nil else { return false }
    if defaults.bool(forKey: Self.nativeWebAutoAdoptDisabledKey) {
      guard clearExplicitSignOut else { return false }
      let session = try await mintMatchingNativeWebSession(
        expectedSteamID: String(account), fallbackPersona: nil, at: now())
      guard generation == webSignOutGeneration, !Task.isCancelled else { throw CancellationError() }
      guard steamWebSession == nil else { return true }
      defaults.removeObject(forKey: Self.nativeWebAutoAdoptDisabledKey)
      installSteamWebSession(session)
      return true
    }
    guard try await currentSteamWebSession() != nil else { return false }
    refreshBrowseAfterWebSignIn()
    return true
  }

  /// Forgets the Steam Community session, here and on this Mac; Steam's own sign-in window keeps
  /// no cookie either. An account's own list that is loading is stopped, and one on show is
  /// emptied, while another list already loading in its place goes on. Any other list on show
  /// is read again as anyone sees it. Throws, still signed in with the list on show, when the
  /// keychain keeps the saved session: the next launch would restore it.
  func signOutOfSteamWeb() throws {
    // First, so a session the keychain keeps stays signed in here too, list and all.
    try webSessions?.remove()
    webSignOutGeneration &+= 1
    defaults.set(true, forKey: Self.nativeWebAutoAdoptDisabledKey)
    dropSteamWebSession()
    let loadsPersonal = source.isPersonal
    let reads = committedQuery != nil || isLoading
    if loadsPersonal { cancelSearch() }
    if loadsPersonal || committedQuery?.source.isPersonal == true { clearResults() }
    if !loadsPersonal && reads { search() }
  }

  /// The session to read with: the one held, renewed first when its cookie has run out, or minted
  /// from the QR client refresh token when one is signed in. Readers that arrive during a renewal
  /// wait for that one. Steam refusing the renewal throws `SteamSignInRequired`; the caller forgets
  /// the session.
  func currentSteamWebSession() async throws -> SteamWebSession? {
    if let webSessionRestore, steamWebSession == nil { await webSessionRestore.value }
    let currentTime = now()
    if let session = steamWebSession, !session.isExpired(at: currentTime) { return session }
    if let nativeSessionRestore { await nativeSessionRestore.value }
    return try await renewOrMintSteamWebSession(at: currentTime)
  }

  /// The session a page of `query` is read with. An account's own list needs one; any other is
  /// read with the session when there is one, so Steam lists what it shows that account (the
  /// age-rated items its preferences allow, as its region allows), and anonymously without.
  /// A session Steam refuses to renew is forgotten and such a list read anonymously.
  func readingSession(for query: WorkshopQuery) async throws -> SteamWebSession? {
    if query.source.isPersonal { return try await currentSteamWebSession() }
    do {
      return try await currentSteamWebSession()
    } catch is SteamSignInRequired {
      if let held = steamWebSession, held.isExpired(at: now()) { forgetSteamWebSession(endedWith: held) }
      return nil
    } catch where steamWebSession == nil || steamWebSession?.needsRenewal(at: now()) == false {
      // An opportunistic native token mint that could not reach Steam leaves public browsing intact.
      return nil
    }
  }

  /// Saves `session` for later launches. The store logs a failure.
  func persist(_ session: SteamWebSession) {
    try? webSessions?.save(session)
  }

  /// Forgets `session` once Steam has ended it, unless another sign-in has replaced it since.
  func forgetSteamWebSession(endedWith session: SteamWebSession?) {
    guard let session, steamWebSession?.hasSameCredentials(as: session) == true else { return }
    forgetSteamWebSession()
  }

  /// Drops the session Steam ended, and the saved one with it.
  func forgetSteamWebSession() {
    dropSteamWebSession()
    if committedQuery?.source.isPersonal == true { clearResults() }
    // Steam ended it, so a saved copy the keychain keeps signs no one in; the store logs why.
    try? webSessions?.remove()
  }

  /// Drops the session here; the saved one is the caller's.
  func dropSteamWebSession() {
    webSessionRestore?.cancel()
    webSessionRenewal?.cancel()
    webSessionRenewal = nil
    personaTask?.cancel()
    personaTask = nil
    personaAttemptedCookie = nil
    steamWebSession = nil
    subscribedIDs = []
    subscriptionsReadFor = nil
  }

  // MARK: - Helpers

  private func clearRefusedDownloadRequests() {
    var changed = false
    for index in downloadRequests.indices where downloadRequests[index].refused {
      downloadRequests[index].refused = false
      changed = true
    }
    if changed { persistDownloadRequests() }
  }

  private func adoptApprovedQRWebCookie(_ cookie: String?, steamID: String) {
    guard let cookie,
      let base = SteamWebSession(cookie: cookie), base.steamID == steamID
    else { return }
    let existingName = steamWebSession?.steamID == base.steamID ? steamWebSession?.personaName : nil
    let session = existingName.map(base.withPersonaName) ?? base
    installSteamWebSession(session)
  }

  private func resolvedWebSignInSession(from cookies: WebSignInCookies) async throws -> SteamWebSession {
    let unusable = WorkshopFailure(
      message: String(localized: "Steam’s sign-in finished without a session this app can use. Try signing in again."))
    guard var session = SteamWebSession(cookie: cookies.session, refresh: cookies.companion) else {
      throw unusable
    }
    if cookies.requiresSessionTransfer {
      guard session.refreshToken != nil else { throw unusable }
      do { session = try await service.renew(session) } catch is SteamSignInRequired { throw unusable }
    }
    return session
  }

  private func installSteamWebSession(_ session: SteamWebSession) {
    webSessionRenewal?.cancel()
    webSessionRenewal = nil
    steamWebSession = session
    refreshBrowseAfterWebSignIn()
    persist(session)
  }

  private func refreshBrowseAfterWebSignIn() {
    if source.isPersonal || isLoading { search(); return }
    if committedQuery != nil { search() }
  }

  private func renewOrMintSteamWebSession(at currentTime: Date) async throws -> SteamWebSession? {
    let expired = steamWebSession
    let usesWebRenewal = expired?.needsRenewal(at: currentTime) == true
    let hasNativeFallback = canDeriveWebSessionFromNative(for: expired?.steamID) != nil
    guard usesWebRenewal || hasNativeFallback else { return expired }
    let renewal = webSessionRenewal ?? startSteamWebRenewal(
      expired: expired, usesWebRenewal: usesWebRenewal, at: currentTime)
    webSessionRenewal = renewal
    do {
      let renewed = try await renewal.value
      commitRenewedWebSession(renewed, replacing: expired, renewal: renewal)
      return steamWebSession
    } catch {
      if webSessionRenewal == renewal { webSessionRenewal = nil }
      if error is SteamSignInRequired, let expired { forgetSteamWebSession(endedWith: expired) }
      throw error
    }
  }

  private func startSteamWebRenewal(
    expired: SteamWebSession?, usesWebRenewal: Bool, at currentTime: Date
  ) -> Task<SteamWebSession, Error> {
    Task { @MainActor [weak self, service] in
      if let expired, usesWebRenewal {
        do { return try await service.renew(expired) } catch is SteamSignInRequired {}
      }
      guard let self else { throw SteamSignInRequired() }
      return try await self.mintMatchingNativeWebSession(
        expectedSteamID: expired?.steamID, fallbackPersona: expired?.personaName, at: currentTime)
    }
  }

  private func mintMatchingNativeWebSession(
    expectedSteamID: String?, fallbackPersona: String?, at currentTime: Date
  ) async throws -> SteamWebSession {
    guard let native = canDeriveWebSessionFromNative(for: expectedSteamID),
      let token = native.token
    else { throw SteamSignInRequired() }
    let mintedSteamID = String(token.steamID)
    let persona = (expectedSteamID == mintedSteamID ? fallbackPersona : nil)
    do {
      return try await native.mintWebSession(personaName: persona, at: currentTime)
    } catch SteamNativeSession.Failure.notSignedIn, SteamNativeSession.Failure.signInExpired {
      throw SteamSignInRequired()
    }
  }

  private func commitRenewedWebSession(
    _ renewed: SteamWebSession, replacing expired: SteamWebSession?, renewal: Task<SteamWebSession, Error>
  ) {
    guard webSessionRenewal == renewal else { return }
    webSessionRenewal = nil
    guard sessionUnchanged(since: expired), expired == nil || expired?.steamID == renewed.steamID else { return }
    let keptPersona = steamWebSession?.steamID == renewed.steamID ? steamWebSession?.personaName : nil
    let merged = keptPersona.map(renewed.withPersonaName) ?? renewed
    steamWebSession = merged
    persist(merged)
  }

  private func sessionUnchanged(since expired: SteamWebSession?) -> Bool {
    guard let expired else { return steamWebSession == nil }
    return steamWebSession?.hasSameCredentials(as: expired) == true
  }

  private func canDeriveWebSessionFromNative(for steamID: String? = nil) -> SteamNativeSession? {
    guard let nativeSession, let token = nativeSession.token,
      !token.isExpired(at: now()), token.audiences.contains("web")
    else { return nil }
    let nativeID = String(token.steamID)
    if let steamID, steamID != nativeID { return nil }
    if steamID == nil, defaults.bool(forKey: Self.nativeWebAutoAdoptDisabledKey) { return nil }
    return nativeSession
  }
}
