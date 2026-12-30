import SwiftUI
import XCTest

@testable import WallpaperMachine

/// A batch waits for review and adds only the items still missing.
/// An offline profile, collection and details endpoint stand in for Steam.
@MainActor
final class PanelWorkshopSubscriptionsTests: MediaPanelTestCase {
  private func makePanel(
    subscribed: [String: String], supportPrompt: SupportPromptStore? = nil
  ) throws -> BrowsingPanel {
    SubscriptionsProtocol.subscribed = subscribed
    SubscriptionsProtocol.resetPageCount()
    addTeardownBlock {
      SubscriptionsProtocol.subscribed = [:]
      SubscriptionsProtocol.favorites = [:]
      SubscriptionsProtocol.collections = [:]
      SubscriptionsProtocol.accountName = nil
      SubscriptionsProtocol.tags = [:]
      SubscriptionsProtocol.unknownSizes = []
      SubscriptionsProtocol.unavailable = []
      SubscriptionsProtocol.holdDetails = false
      SubscriptionsProtocol.finishHeldRead()
      SubscriptionsProtocol.unreachable = false
      SubscriptionsProtocol.sessionEnded = false
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SubscriptionsProtocol.self]
    let panel = try makeBrowsingPanel(
      service: WorkshopService(session: URLSession(configuration: configuration)), supportPrompt: supportPrompt)
    panel.controller.signInToSteamWeb = { WebSignInCookies(session: "76561198000000001%7C%7C0123456789abcdef0123") }
    return panel
  }

  private func signIn(_ panel: BrowsingPanel) async throws {
    try await panel.controller.steamWebSignIn()
    await panel.controller.steamWebSignInTask?.value
  }

  private func installed(_ ids: [String]) -> BridgeLibrarySnapshot {
    BridgeLibrarySnapshot(
      wallpapers: ids.map {
        BridgeWallpaperEntry(
          id: $0, title: $0, kind: .video, supported: true, active: false, selected: false, previewPath: nil)
      },
      scanStatus: BridgeLibraryScanStatus(scanning: false, done: 0, total: 0), sceneCount: 0,
      videoCount: UInt64(ids.count), webpageCount: 0, unknownCount: 0)
  }

  /// The Workshop page marks the subscriptions of whoever is signed in now: after a sign-out and
  /// a new sign-in (here the same account), the next visit reads them again.
  func testTheWorkshopPageReadsTheMarksAgainForANewSignIn() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    try await panel.workshop.signInToSteamWeb {
      WebSignInCookies(session: "76561198000000001%7C%7C0123456789abcdef0123")
    }
    panel.controller.workshopBrowser.pageAppeared()
    try await waitFor { panel.workshop.subscribedIDs == ["111"] }

    try panel.workshop.signOutOfSteamWeb()
    SubscriptionsProtocol.subscribed = ["222": "Video"]
    try await panel.workshop.signInToSteamWeb {
      WebSignInCookies(session: "76561198000000001%7C%7Cfedcba9876543210fedc")
    }
    panel.controller.workshopBrowser.pageAppeared()
    try await waitFor { panel.workshop.subscribedIDs == ["222"] }
  }

  /// A marks read that fails says so in the banner, naming what could not be read as well as
  /// Steam's reason, and the next visit to the page tries again.
  func testAFailedMarksReadIsReportedAndTriedAgainOnTheNextVisit() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    try await panel.workshop.signInToSteamWeb {
      WebSignInCookies(session: "76561198000000001%7C%7C0123456789abcdef0123")
    }
    SubscriptionsProtocol.unreachable = true
    panel.controller.errors.actionError = nil
    panel.controller.workshopBrowser.pageAppeared()
    try await waitFor { panel.controller.errors.actionError != nil }
    let message = try XCTUnwrap(panel.controller.errors.actionError)
    let reason = URLError(.notConnectedToInternet).localizedDescription
    XCTAssertTrue(message.hasSuffix(reason), "Steam's reason ends the line: \(message)")
    XCTAssertGreaterThan(message.count, reason.count, "the line also says what could not be read")
    XCTAssertEqual(panel.workshop.subscribedIDs, [])
    XCTAssertNotNil(panel.workshop.steamWebSession, "a connection failure keeps the sign-in")

    SubscriptionsProtocol.unreachable = false
    panel.controller.workshopBrowser.pageAppeared()
    try await waitFor { panel.workshop.subscribedIDs == ["111"] }
  }

  /// Issue #231: when a saved Steam Community session expires and Steam redirects the
  /// subscriptions page to `/login/home/` (its SSR sign-in page), the marks read forgets the
  /// ended session instead of reporting an unreadable Workshop page on every visit, and Your
  /// subscriptions offers signing in again.
  func testAnExpiredSessionRedirectedToSignInIsForgottenInsteadOfReportingAnUnreadablePage() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    try await panel.workshop.signInToSteamWeb {
      WebSignInCookies(session: "76561198000000001%7C%7C0123456789abcdef0123")
    }
    SubscriptionsProtocol.sessionEnded = true
    panel.controller.errors.actionError = nil
    panel.controller.workshopBrowser.pageAppeared()
    try await waitFor { panel.controller.errors.actionError != nil }
    XCTAssertEqual(
      panel.controller.errors.actionError,
      "Steam asked you to sign in again. Sign in to Steam to see your subscriptions.")
    XCTAssertNil(panel.workshop.steamWebSession)
    XCTAssertFalse(panel.controller.workshopBrowse.isSignedInToSteam)

    panel.controller.errors.actionError = nil
    panel.controller.workshopBrowser.pageAppeared()
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertNil(panel.controller.errors.actionError, "the forgotten session is not asked about again")
  }

  private func confirmReview(_ panel: BrowsingPanel) async throws {
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertNil(review.failure)
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty, "Reading Steam does not queue anything")
    await review.submit()
    XCTAssertEqual(review.receipt?.added, review.selected.count)
    panel.controller.downloads.closeWorkshopReview()
  }

  func testTheSameNineteenItemsAreReviewedFromEachListAndTheFirstImport() async throws {
    let ids = (100...118).map(String.init)
    let members = Dictionary(uniqueKeysWithValues: ids.map { ($0, "Video") })
    let panel = try makePanel(subscribed: members)
    SubscriptionsProtocol.favorites = members
    SubscriptionsProtocol.collections["999"] = ids.map { ($0, "Video") }
    for id in ids { SubscriptionsProtocol.tags[id] = ["Video", "Nature", "Everyone"] }
    for id in 113...116 { SubscriptionsProtocol.tags[String(id)] = ["Video", "Retro", "Everyone"] }
    SubscriptionsProtocol.tags["117"] = ["Video", "Nature", "mAtUrE"]
    SubscriptionsProtocol.tags["118"] = ["Video", "Nature", "Questionable"]
    SubscriptionsProtocol.unknownSizes = ["112", "116"]
    panel.store.librarySnapshot = installed(Array(ids.prefix(6)))
    panel.workshop.tags = ["Nature"]
    let paused = WorkshopItem(id: "106", title: "Paused", creator: "", summary: "",
      previewURL: nil, tags: ["Video"], size: 1, subscriptions: 0)
    panel.workshop.downloadRequests = [
      WorkshopDownloadRequest(id: paused.id, item: paused, account: "test", rememberSession: false,
                              includesResources: false, isPaused: true)
    ]
    panel.controller.downloads.readAvailableDiskSpace = { _ in 8_400_000_000 }
    let controller = panel.controller
    XCTAssertNil(panel.workshop.committedQuery)
    for entry in 0...3 {
      switch entry {
      case 0: _ = try await controller.importSteamSubscriptions()
      case 1: try await controller.downloadFavoriteWorkshopItems()
      case 2: try await controller.downloadCollectionWorkshopItems(id: "999")
      default: try await controller.downloadSubscribedWorkshopItems()
      }
      let review = try XCTUnwrap(controller.downloads.workshopReview)
      let batch = try XCTUnwrap(review.batch)
      XCTAssertEqual(batch.total, 19)
      XCTAssertEqual(batch.installed, 6)
      XCTAssertEqual(batch.queued, 1)
      XCTAssertEqual(batch.hiddenByAge, 2)
      XCTAssertEqual(review.scope, .matching)
      XCTAssertEqual(review.selected.map(\.id), (107...112).map(String.init))
      XCTAssertEqual(WorkshopBatch.Estimate(review.selected).bytes, 5 * 2048)
      XCTAssertEqual(WorkshopBatch.Estimate(review.selected).unknown, 1)
      review.scope = .withinAgeFilters
      XCTAssertEqual(review.selected.map(\.id), (107...116).map(String.init))
      XCTAssertEqual(WorkshopBatch.Estimate(review.selected).unknown, 2)
      review.selectVisible(false)
      XCTAssertTrue(review.selected.isEmpty)
      review.selectVisible(true)
      review.include("113", false)
      XCTAssertEqual(review.selected.count, 9)
      review.scope = .matching
      XCTAssertEqual(review.selected.count, 6)
      XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["106"])
      XCTAssertTrue(panel.workshop.downloadRequests[0].isPaused)
      if entry < 3 {
        controller.downloads.closeWorkshopReview()
        await review.submit()
        XCTAssertNil(review.receipt, "a dismissed sheet cannot submit")
      } else {
        try await waitFor { controller.downloads.availableDiskSpaceBytes == 8_400_000_000 }
        panel.store.librarySnapshot = installed(Array(ids.prefix(6)) + ["108"])
        await review.submit()
        await review.submit()
        XCTAssertEqual(review.receipt, .init(added: 5, skipped: 1))
        XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["106", "107", "109", "110", "111", "112"])
        XCTAssertTrue(panel.workshop.downloadRequests[0].isPaused)
        XCTAssertTrue(panel.workshop.downloadRequests.dropFirst().allSatisfy { $0.missingOnly == true })
        let stored = try XCTUnwrap(panel.workshop.downloadRequests.last?.ageFilter)
        XCTAssertEqual(stored.excluded, ["mature", "questionable"])
        XCTAssertTrue(stored.required.isEmpty, "the preset base need not have the selected genre")
      }
    }
  }

  func testAnItemInstalledWhileSteamAnswersNeverAppearsInReview() async throws {
    let panel = try makePanel(subscribed: ["111": "Video", "222": "Video"])
    try await signIn(panel)
    SubscriptionsProtocol.holdDetails = true
    let reading = Task { try await panel.controller.downloadSubscribedWorkshopItems() }
    try await waitFor { SubscriptionsProtocol.isWaiting }
    panel.store.librarySnapshot = installed(["111"])
    SubscriptionsProtocol.finishHeldRead()
    try await reading.value
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertEqual(review.batch?.installed, 1)
    XCTAssertEqual(review.selected.map(\.id), ["222"])
    // Removing the other copy before confirmation must not add an unseen wallpaper.
    panel.store.librarySnapshot = installed([])
    await review.submit()
    XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["222"])
  }

  func testReviewFitsTheMinimumWindowForEveryLanguage() async throws {
    let panel = try makePanel(subscribed: Dictionary(uniqueKeysWithValues: (1...15).map { (String($0), "Video") }))
    SubscriptionsProtocol.unknownSizes = ["2", "4"]
    SubscriptionsProtocol.unavailable = ["6"]
    SubscriptionsProtocol.tags["12"] = ["Video", "Questionable"]
    SubscriptionsProtocol.accountName = String(repeating: "Long account ", count: 20)
    try await signIn(panel)
    try await panel.controller.downloadSubscribedWorkshopItems()
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    for language in AppLanguage.supported.map(\.tag) {
      let settings = AppLanguageStore(defaults: try TemporaryDefaults.make(for: self).defaults, systemLanguages: [language])
      PanelLocale.shared.bind(to: settings)
      let view = NSHostingView(rootView: WorkshopReviewSheet(review: review)
        .environment(panel.controller).panelTheme(theme: panel.controller.theme, locale: PanelLocale.shared))
      let size = view.fittingSize
      XCTAssertGreaterThan(size.height, 180, "the review content must be present")
      XCTAssertLessThanOrEqual(size.height, 520, language)
      XCTAssertLessThanOrEqual(size.width, 521, language)
    }
    PanelLocale.shared.bind(to: panel.controller.appLanguage)
  }

  func testBroadeningRetainsPositiveAndExcludedRatingsAndSkipsMissingDetails() async throws {
    let panel = try makePanel(subscribed: [:])
    SubscriptionsProtocol.collections["77"] = (1...6).map { (String($0), "Video") }
    SubscriptionsProtocol.tags = [
      "1": ["Video", "Unspecified"], "2": ["Video", "Everyone"],
      "3": [], "4": ["Video", "Mature"], "5": ["Video", "Questionable"],
    ]
    SubscriptionsProtocol.unavailable = ["6"]
    try await panel.controller.downloadCollectionWorkshopItems(id: "77")
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertEqual(review.selected.map(\.id), ["2", "3"])
    review.scope = .withinAgeFilters
    XCTAssertEqual(review.selected.map(\.id), ["1", "2", "3"])
    XCTAssertEqual(review.batch?.unavailable, 1)
    XCTAssertEqual(review.batch?.hiddenByAge, 2, "including the fourth child, beyond browse sampling")
    panel.workshop.tags = ["EVERYONE"]
    XCTAssertTrue(review.isStale)
    await review.submit()
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
    await review.refresh()
    review.scope = .withinAgeFilters
    XCTAssertEqual(review.selected.map(\.id), ["2"], "unrated is not Everyone")
    panel.workshop.tags = []
    panel.workshop.excludedTags = ["Everyone"]
    await review.refresh()
    review.scope = .withinAgeFilters
    XCTAssertEqual(review.selected.map(\.id), ["1", "3", "4", "5"])
  }

  func testReviewAcrossPagesUsesTheNewAgeFilterEvenIfRefreshingTheGridFailed() async throws {
    let ids = (1000...1109).map(String.init)
    let panel = try makePanel(subscribed: Dictionary(uniqueKeysWithValues: ids.map { ($0, "Video") }))
    SubscriptionsProtocol.tags = ["1001": ["Video", "Mature"], "1109": ["Video", "Mature"]]
    panel.workshop.excludedTags = []
    try await signIn(panel)
    try await panel.controller.openWorkshop(.subscriptions)
    try await waitFor { panel.workshop.hasLoaded && !panel.workshop.isLoading }
    XCTAssertTrue(panel.workshop.items.contains { $0.id == "1001" })
    SubscriptionsProtocol.unreachable = true
    try await panel.controller.searchWorkshop(text: "", sort: .newest, tags: [], excludedTags: ["Mature"])
    try await waitFor { !panel.workshop.isLoading }
    XCTAssertNotNil(panel.workshop.failedRequest)
    XCTAssertEqual(panel.workshop.committedQuery?.excludedTags, [], "the old page is still on screen")
    try await panel.controller.downloadSubscribedWorkshopItems()
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertNotNil(review.failure)
    XCTAssertNil(review.batch)
    SubscriptionsProtocol.unreachable = false
    await review.refresh()
    XCTAssertNil(review.failure)
    XCTAssertEqual(review.batch?.total, 110)
    XCTAssertEqual(review.batch?.hiddenByAge, 2)
    review.scope = .withinAgeFilters
    XCTAssertEqual(review.selected.map(\.id), ids.filter { !["1001", "1109"].contains($0) })
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
  }

  func testCancellationWhileReadingCannotReopenOrSubmitTheSheet() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    try await signIn(panel)
    SubscriptionsProtocol.holdDetails = true
    let loading = Task { try await panel.controller.downloadSubscribedWorkshopItems() }
    try await waitFor { SubscriptionsProtocol.isWaiting }
    panel.controller.downloads.closeWorkshopReview()
    try await loading.value
    XCTAssertFalse(panel.controller.downloads.isWorkshopReviewOpen)
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
  }

  func testAChangedSubscriptionCannotBeQueuedFromAPreviouslyReadList() async throws {
    let panel = try makePanel(subscribed: ["111": "Video", "222": "Video"])
    try await signIn(panel)
    try await panel.controller.downloadSubscribedWorkshopItems()
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertEqual(review.selected.map(\.id), ["111", "222"])
    try await panel.workshop.setSubscribed(false, itemID: "111")
    SubscriptionsProtocol.subscribed = ["222": "Video"]
    XCTAssertTrue(review.isStale)
    await review.submit()
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
    await review.refresh()
    XCTAssertEqual(review.selected.map(\.id), ["222"])
    await review.submit()
    XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["222"])
  }

  func testAccountChangesWhileAConfirmationWaitsInvalidateTheReview() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    try await signIn(panel)
    try await panel.controller.downloadSubscribedWorkshopItems()
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    let gate = Gate()
    let held = Task { await panel.store.commands.run { await gate.wait() } }
    try await waitFor { panel.store.commands.isBusy }
    let submit = Task { await review.submit() }
    try await waitFor { !panel.store.commands.waiting.isEmpty }
    try panel.workshop.signOutOfSteamWeb()
    await gate.open()
    _ = await held.value
    await submit.value
    XCTAssertTrue(review.isStale)
    XCTAssertNil(review.receipt)
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
  }

  func testOnlyWhatTheLibraryLacksIsRequestedAndApplicationsAreSkipped() async throws {
    let panel = try makePanel(subscribed: ["111": "Video", "222": "Application", "333": "Scene", "444": "Video"])
    panel.store.librarySnapshot = installed(["111"])
    try await signIn(panel)
    panel.controller.errors.actionError = "An earlier failure"

    try await panel.controller.downloadSubscribedWorkshopItems()
    try await confirmReview(panel)
    XCTAssertEqual(
      Set(panel.workshop.downloadRequests.map(\.id)), ["333", "444"],
      "111 is installed and 222 is an Application, which cannot run here")
    XCTAssertNil(panel.controller.errors.actionError, "asking clears an older banner first")
  }

  func testWhenNothingIsMissingTheActionSaysSo() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    panel.store.librarySnapshot = installed(["111"])
    try await signIn(panel)
    await panel.controller.launch("subscribed") {
      try await panel.controller.downloadSubscribedWorkshopItems()
    }.value
    XCTAssertNil(panel.controller.errors.message)
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertEqual(review.batch?.installed, 1)
    XCTAssertTrue(review.selected.isEmpty)
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
  }

  func testSignedOutTheSteamReadFailsAndTheSessionIsForgotten() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    await panel.controller.launch("subscribed") {
      try await panel.controller.downloadSubscribedWorkshopItems()
    }.value
    XCTAssertEqual(
      panel.controller.errors.message,
      "Steam asked you to sign in again. Sign in to Steam to see your subscriptions.")
    XCTAssertFalse(panel.controller.workshopBrowse.isSignedInToSteam)
  }

  func testTheRequestsWaitInTheCommandQueueAndTheSteamReadDoesNot() async throws {
    let panel = try makePanel(subscribed: ["333": "Scene", "444": "Video"])
    try await signIn(panel)
    let gate = Gate()
    let held = Task { await panel.store.commands.run { await gate.wait() } }
    try await waitFor { panel.store.commands.isBusy }
    try await panel.controller.downloadSubscribedWorkshopItems()
    let review = try XCTUnwrap(panel.controller.downloads.workshopReview)
    XCTAssertTrue(panel.store.commands.waiting.isEmpty)
    let subscribed = Task { await review.submit() }
    // Steam is read while another command holds the queue; only the requests wait for it.
    try await waitFor { !panel.store.commands.waiting.isEmpty }
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty, "the requests wait their turn")
    panel.store.librarySnapshot = installed(["444"])
    await gate.open()
    _ = await held.value
    await subscribed.value
    XCTAssertEqual(review.receipt, .init(added: 1, skipped: 1))
    XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["333"])
  }

  // MARK: Import my subscriptions

  /// The one-time offer's import signs in to Steam Community first, then reviews what the library
  /// lacks. A sign-in window closed first changes nothing and leaves the offer open; signing in
  /// spends it, since whoever signed in found the feature.
  func testImportSignsInFirstThenQueuesWhatTheLibraryLacks() async throws {
    let prompt = SupportPromptStore(defaults: try TemporaryDefaults.make(for: self).defaults)
    let panel = try makePanel(subscribed: ["111": "Video", "333": "Scene"], supportPrompt: prompt)
    panel.store.librarySnapshot = installed(["111"])
    let signIn = panel.controller.signInToSteamWeb
    panel.controller.signInToSteamWeb = { nil }

    let closed = try await panel.controller.importSteamSubscriptions()
    XCTAssertNil(closed)
    XCTAssertTrue(panel.workshop.downloadRequests.isEmpty)
    XCTAssertEqual(prompt.pendingPrompt(welcomeSeen: true, telemetryOn: true, steamSignedIn: true), .subscriptions)

    panel.controller.signInToSteamWeb = signIn
    let matching = try await panel.controller.importSteamSubscriptions()
    XCTAssertEqual(matching, 1)
    XCTAssertEqual(SubscriptionsProtocol.pageCount, 1, "the review should not read every page twice")
    XCTAssertTrue(panel.workshop.subscriptionsKnown)
    XCTAssertEqual(panel.workshop.subscribedIDs, ["111", "333"])
    try await confirmReview(panel)
    XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["333"])
    XCTAssertNil(prompt.pendingPrompt(welcomeSeen: true, telemetryOn: true, steamSignedIn: true))
  }

  /// The offer to someone who never met the import: choosing it spends the offer at once, then the
  /// sign-in hands off to review without automatically starting downloads.
  func testTheOfferSpendsItselfAndImports() async throws {
    let prompt = SupportPromptStore(defaults: try TemporaryDefaults.make(for: self).defaults)
    let panel = try makePanel(subscribed: ["333": "Scene"], supportPrompt: prompt)
    try await panel.controller.supportPromptChoice(.importSubscriptions, for: .subscriptions)
    XCTAssertNil(prompt.pendingPrompt(welcomeSeen: true, telemetryOn: true, steamSignedIn: true))
    await panel.controller.steamWebSignInTask?.value
    try await confirmReview(panel)
    XCTAssertEqual(panel.workshop.downloadRequests.map(\.id), ["333"])
    XCTAssertNil(panel.controller.errors.message)
  }

  // MARK: Favorites and collections batch download

  func testDownloadFavoriteWorkshopItemsSkipsInstalledAndApplicationsAndCachesPersonaName() async throws {
    let panel = try makePanel(subscribed: ["111": "Video"])
    SubscriptionsProtocol.favorites = ["111": "Video", "222": "Application", "333": "Scene", "444": "Video"]
    SubscriptionsProtocol.accountName = "Stargazer"
    panel.store.librarySnapshot = installed(["111"])
    try await signIn(panel)

    try await panel.controller.downloadFavoriteWorkshopItems()
    try await confirmReview(panel)
    XCTAssertEqual(
      Set(panel.workshop.downloadRequests.map(\.id)), ["333", "444"],
      "111 is installed and 222 is an Application")
    XCTAssertEqual(panel.controller.workshopBrowse.steamWebPersonaName, "Stargazer")

    panel.store.librarySnapshot = installed(["111", "333", "444"])
    await panel.controller.launch("favorites") {
      try await panel.controller.downloadFavoriteWorkshopItems()
    }.value
    XCTAssertNil(panel.controller.errors.message)
    let batch = try XCTUnwrap(panel.controller.downloads.workshopReview?.batch)
    XCTAssertEqual(batch.installed, 3)
    XCTAssertEqual(batch.unavailable, 1)
    XCTAssertTrue(batch.withinAgeFilters.isEmpty)
  }

  func testDownloadCollectionWorkshopItemsSkipsInstalledAndApplicationsAndReportsWhenComplete() async throws {
    let panel = try makePanel(subscribed: [:])
    SubscriptionsProtocol.collections["999"] = [
      ("111", "Video"), ("222", "Application"), ("333", "Scene"), ("444", "Video"),
    ]
    panel.store.librarySnapshot = installed(["111"])

    try await panel.controller.downloadCollectionWorkshopItems(id: "999")
    try await confirmReview(panel)
    XCTAssertEqual(
      Set(panel.workshop.downloadRequests.map(\.id)), ["333", "444"],
      "111 is installed and 222 is an Application")

    panel.store.librarySnapshot = installed(["111", "333", "444"])
    await panel.controller.launch("collection:999") {
      try await panel.controller.downloadCollectionWorkshopItems(id: "999")
    }.value
    XCTAssertNil(panel.controller.errors.message)
    let batch = try XCTUnwrap(panel.controller.downloads.workshopReview?.batch)
    XCTAssertEqual(batch.installed, 3)
    XCTAssertEqual(batch.unavailable, 1)
    XCTAssertTrue(batch.withinAgeFilters.isEmpty)
  }
}

private actor Gate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiters.append($0) }
  }
  func open() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

/// Steam: the subscriptions/favorites profile page of one account, collections, and item details.
private final class SubscriptionsProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var subscribed: [String: String] = [:]
  nonisolated(unsafe) static var favorites: [String: String] = [:]
  nonisolated(unsafe) static var collections: [String: [(id: String, kind: String)]] = [:]
  nonisolated(unsafe) static var accountName: String?
  nonisolated(unsafe) static var tags: [String: [String]] = [:]
  nonisolated(unsafe) static var unknownSizes = Set<String>()
  nonisolated(unsafe) static var unavailable = Set<String>()
  nonisolated(unsafe) static var holdDetails = false
  private static let lock = NSLock()
  nonisolated(unsafe) private static var subscriptionPages = 0
  static var pageCount: Int { lock.withLock { subscriptionPages } }
  static func resetPageCount() { lock.withLock { subscriptionPages = 0 } }
  nonisolated(unsafe) private static var held: SubscriptionsProtocol?
  static var isWaiting: Bool { lock.withLock { held != nil } }

  static func finishHeldRead() {
    let waiting = lock.withLock {
      defer { held = nil }
      return held
    }
    if let waiting, let url = waiting.request.url { waiting.deliver(url) }
  }
  /// The subscriptions page cannot be reached while this is set.
  nonisolated(unsafe) static var unreachable = false
  /// Steam redirects the subscriptions page to its SSR sign-in page while this is set.
  nonisolated(unsafe) static var sessionEnded = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    if url.host == "steamcommunity.com", url.path.contains("myworkshopfiles"), Self.sessionEnded {
      let login = URL(string: "https://steamcommunity.com/login/home/?goto=%2Fprofiles%2F1%2Fmyworkshopfiles%2F")!
      let redirect = HTTPURLResponse(
        url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": login.absoluteString])!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: login), redirectResponse: redirect)
      return
    }
    if Self.holdDetails && url.path.contains("GetPublishedFileDetails") {
      Self.lock.withLock { Self.held = self }
      return
    }
    deliver(url)
  }

  private func deliver(_ url: URL) {
    guard let body = Self.body(for: url, request: request) else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(
      self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {
    Self.lock.withLock {
      if Self.held === self { Self.held = nil }
    }
  }

  private static func body(for url: URL, request: URLRequest) -> Data? {
    if url.host == "steamcommunity.com", url.path == "/sharedfiles/unsubscribe" {
      return Data(#"{"success":1}"#.utf8)
    }
    if url.host == "steamcommunity.com", url.path.hasPrefix("/login") {
      return Data("""
        <!DOCTYPE html><html lang="en"><head><title>Steam Community :: Sign In</title></head><body>
        <script type="application/json" id="valve-ssr-data">{"route":"/login/home","UserConfig":{"logged_in":false,"steamid":"0"}}</script>
        </body></html>
        """.utf8)
    }
    if url.host == "steamcommunity.com", url.path.contains("myworkshopfiles") {
      if unreachable { return nil }
      // Without the session cookie Steam shows its sign-in page.
      guard request.value(forHTTPHeaderField: "Cookie")?.hasPrefix("steamLoginSecure=") == true else {
        return Data("<html><head><title>Sign In</title></head><body></body></html>".utf8)
      }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let filter = query.first { $0.name == "browsefilter" }?.value
      if filter != "myfavorites" { lock.withLock { subscriptionPages += 1 } }
      let items = filter == "myfavorites" ? favorites : subscribed
      let page = Int(query.first { $0.name == "p" }?.value ?? "") ?? 1
      let start = max(0, page - 1) * WorkshopService.pageSize
      let slice = items.keys.sorted().dropFirst(start).prefix(WorkshopService.pageSize)
      let rows = slice.map {
        "<div class=\"workshopItemSubscription \" id=\"Subscription\($0)\"></div>"
      }.joined()
      let count = items.count
      let header = accountName.map { "<span id=\"account_pulldown\">\($0)</span>" } ?? ""
      return Data("<html><head><title>Steam Community</title></head><body>\(header)\(rows)Showing \(start + 1)-\(start + slice.count) of \(count) entries</body></html>".utf8)
    }
    if url.host == "api.steampowered.com", url.path.contains("/ISteamRemoteStorage/GetCollectionDetails/") {
      let bodyData = readBody(of: request)
      let id = String(decoding: bodyData, as: UTF8.self).split(separator: "&").compactMap { field -> String? in
        let pair = field.split(separator: "=", maxSplits: 1)
        return pair.count == 2 && pair[0].hasPrefix("publishedfileids[") ? String(pair[1]) : nil
      }.first ?? ""
      let children = (collections[id] ?? []).enumerated().map { index, entry in
        ["publishedfileid": entry.id, "sortorder": index, "filetype": 0] as [String: Any]
      }
      return try? JSONSerialization.data(withJSONObject: [
        "response": [
          "result": 1, "resultcount": 1,
          "collectiondetails": [["publishedfileid": id, "result": 1, "children": children]],
        ]
      ])
    }
    if url.host == "api.steampowered.com", url.path.contains("/ISteamRemoteStorage/GetPublishedFileDetails/") {
      let data = readBody(of: request)
      let ids = String(decoding: data, as: UTF8.self).split(separator: "&").compactMap { field -> String? in
        let pair = field.split(separator: "=", maxSplits: 1)
        return pair.count == 2 && pair[0].hasPrefix("publishedfileids[") ? String(pair[1]) : nil
      }
      var kinds = subscribed
      for (id, kind) in favorites { kinds[id] = kind }
      for entries in collections.values {
        for entry in entries { kinds[entry.id] = entry.kind }
      }
      let rows: [[String: Any]] = ids.filter { !unavailable.contains($0) }.map { id in
        let labels = tags[id] ?? [kinds[id] ?? "Video"]
        return [
          "publishedfileid": id, "result": 1, "consumer_app_id": WorkshopApp.id, "title": "W\(id)",
          "tags": labels.map { ["tag": $0] }, "file_size": unknownSizes.contains(id) ? "0" : "2048",
          "subscriptions": 3,
          "time_updated": 1_700_000_000,
        ]
      }
      return try? JSONSerialization.data(
        withJSONObject: ["response": ["result": 1, "resultcount": rows.count, "publishedfiledetails": rows]])
    }
    return nil
  }

  private static func readBody(of request: URLRequest) -> Data {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
      }
    }
    return data
  }
}
