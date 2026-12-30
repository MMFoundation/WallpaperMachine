import Foundation

/// The three full-list actions. A first-run import has a subscriptions source
/// even if the Workshop browser has never opened.
enum WorkshopBatchSource: Equatable, Sendable {
  case subscriptions, favorites, collection(String)

  var requiresAccount: Bool {
    switch self {
    case .subscriptions, .favorites: true
    case .collection: false
    }
  }

  init?(_ source: WorkshopSource) {
    switch source {
    case .subscriptions: self = .subscriptions
    case .favorites: self = .favorites
    case .collection(let id, _): self = .collection(id)
    default: return nil
    }
  }
}

struct WorkshopBatchContents: Sendable {
  let ids: [String]
  let details: [WorkshopItem]
}

/// The terms a person reviewed. An empty filter still requires valid details.
/// A nil filter on a job means this was not a reviewed Workshop batch.
struct WorkshopAgeFilter: Codable, Equatable, Sendable {
  static let ratingTags: Set<String> = ["everyone", "questionable", "mature"]
  let required: Set<String>
  let excluded: Set<String>

  init(tags: [String], excludedTags: [String]) {
    required = Self.ratingTags.intersection(tags.map { $0.lowercased() })
    excluded = Self.ratingTags.intersection(excludedTags.map { $0.lowercased() }).subtracting(required)
  }

  func allows(_ item: WorkshopItem) -> Bool {
    let tags = Set(item.tags.map { $0.lowercased() })
    return required.isSubset(of: tags) && excluded.isDisjoint(with: tags)
  }

  /// Never reveal the title or artwork of a hidden dependency in an error.
  @discardableResult
  func verify(_ id: String, lookup: WorkshopDownloader.ItemDetails) async throws -> WorkshopItem {
    try Task.checkCancellation()
    let listing = await lookup(id)
    try Task.checkCancellation()
    guard let listing, listing.id == id, WorkshopBatch.canDownload(listing)
    else { throw Self.unavailable }
    guard allows(listing) else {
      throw WorkshopFailure(message: String(localized: "This wallpaper or its base is hidden by your age filters. Nothing was installed."))
    }
    return listing
  }

  /// A sign-in, retry or large transfer can outlast the details checked before
  /// the first byte. Recheck both listings before publishing any reviewed item.
  func verifyDelivery(
    _ id: String, permittedBases: Set<String>?, lookup: WorkshopDownloader.ItemDetails
  ) async throws {
    guard let permittedBases else { throw Self.unavailable }
    try await verify(id, lookup: lookup)
    for base in permittedBases { try await verify(base, lookup: lookup) }
  }

  static var unavailable: WorkshopFailure {
    WorkshopFailure(message: String(localized: "Steam couldn’t verify the details of this wallpaper or its base. Nothing was installed. Try again."))
  }
}

/// The actual dependency is only known after the preset arrives. The importer
/// must see the same dependency at publication, even if a cached tree changed.
struct WorkshopPresetDownload: Sendable {
  let downloadID: String?
  let listing: WorkshopItem?
  let permittedBases: Set<String>?

  static func resolve(
    itemID: String, staging: URL, library: URL, requiresFreshBase: Bool,
    ageFilter: WorkshopAgeFilter?, lookup: WorkshopDownloader.ItemDetails
  ) async throws -> Self {
    let importer = WallpaperImportService()
    // Asking for a fresh base discovers its ID even if the library or an
    // interrupted SteamCMD transfer already contains a usable project.
    let dependency = try await importer.presetBaseToDownload(
      itemID, in: staging, library: library, requiresFreshBase: requiresFreshBase || ageFilter != nil)
    guard let ageFilter else {
      return Self(downloadID: dependency, listing: nil, permittedBases: nil)
    }
    guard let dependency else { return Self(downloadID: nil, listing: nil, permittedBases: []) }
    let listing = try await ageFilter.verify(dependency, lookup: lookup)
    let needed = try await importer.presetBaseToDownload(
      itemID, in: staging, library: library, requiresFreshBase: requiresFreshBase)
    if let needed, needed != dependency { throw WorkshopAgeFilter.unavailable }
    return Self(downloadID: needed, listing: listing, permittedBases: [dependency])
  }
}

/// An immutable preview. Only age-eligible details reach the review sheet. The
/// listed size is an estimate since Steam may omit a size or a preset's base.
struct WorkshopBatch: Sendable {
  enum Scope: Hashable { case matching, withinAgeFilters }

  struct Estimate: Equatable {
    var bytes = 0.0
    var unknown = 0
    var count = 0

    init(_ items: [WorkshopItem]) {
      count = items.count
      for item in items {
        if item.size > 0 { bytes += Double(item.size) } else { unknown += 1 }
      }
    }
  }

  let total: Int
  let installed: Int
  let queued: Int
  let unavailable: Int
  let hiddenByAge: Int
  let withinAgeFilters: [WorkshopItem]
  let matching: [WorkshopItem]

  func items(in scope: Scope) -> [WorkshopItem] {
    scope == .matching ? matching : withinAgeFilters
  }

  static func canDownload(_ item: WorkshopItem) -> Bool {
    item.collectionSize == nil && WallpaperImportService.workshopID(item.id) != nil
      && !item.tags.contains { $0.caseInsensitiveCompare("Application") == .orderedSame }
  }

  init(contents: WorkshopBatchContents, installedIDs: Set<String>, queuedIDs: Set<String>,
       tags: [String], excludedTags: [String]) {
    let details = Dictionary(contents.details.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var eligible: [WorkshopItem] = []
    var installed = 0
    var queued = 0
    var unavailable = 0
    var seen = Set<String>()
    for id in contents.ids where seen.insert(id).inserted {
      if installedIDs.contains(id) { installed += 1; continue }
      if queuedIDs.contains(id) { queued += 1; continue }
      guard let item = details[id], Self.canDownload(item) else {
        unavailable += 1
        continue
      }
      eligible.append(item)
    }
    total = seen.count
    self.installed = installed
    self.queued = queued
    self.unavailable = unavailable

    // These are the sidebar's three ratings. "Unspecified" describes genre.
    // An unticked box excludes a tag, whereas an inspector chip can require it.
    // The collection browser's three-child sample is insufficient for downloads.
    let ratings = WorkshopAgeFilter(tags: tags, excludedTags: excludedTags)
    let allowed = WorkshopPage(
      items: eligible.filter(ratings.allows), page: 1, totalPages: 1, totalCount: eligible.count)
    hiddenByAge = eligible.count - allowed.items.count
    withinAgeFilters = allowed.items
    matching = WorkshopService.matching(allowed, tags: tags, excludedTags: excludedTags).items
  }
}

extension WorkshopStore {
  /// No library command waits on a Steam response. Retain the raw IDs so items
  /// omitted from the public details response can be counted as unavailable.
  func batchContents(
    _ source: WorkshopBatchSource, skipping installed: Set<String>, order: WorkshopFavoritesOrder
  ) async throws -> WorkshopBatchContents {
    let members: [String]
    switch source {
    case .collection(let id):
      members = try await service.collectionItemIDs(id: id)
    case .subscriptions:
      guard let result = try await readSubscriptions() else { throw SteamSignInRequired() }
      members = result.ids
    case .favorites:
      var used: SteamWebSession?
      let generation = webSignOutGeneration
      do {
        guard let session = try await currentSteamWebSession() else { throw SteamSignInRequired() }
        used = session
        let result = try await service.favoriteIDsAndName(account: session, order: order)
        try Task.checkCancellation()
        guard generation == webSignOutGeneration, steamWebSession?.steamID == session.steamID else {
          throw CancellationError()
        }
        rememberSteamWebPersonaName(result.name, for: session)
        members = result.ids
      } catch is SteamSignInRequired {
        if generation == webSignOutGeneration { forgetSteamWebSession(endedWith: used) }
        throw SteamSignInRequired()
      }
    }
    try Task.checkCancellation()
    var seen = Set<String>()
    let ids = members.filter { seen.insert($0).inserted }
    let details = try await service.details(ids: ids.filter { !installed.contains($0) }, fresh: true)
    try Task.checkCancellation()
    return WorkshopBatchContents(ids: ids, details: details)
  }

  /// Setup requests and restored jobs own their choices and any partial files.
  /// Only an explicit resume can restart them.
  var batchReservedIDs: Set<String> {
    Set(downloadRequests.map(\.id))
      .union(downloader.downloads.lazy.filter { $0.isPending || $0.isPaused }.map(\.id))
  }
}
