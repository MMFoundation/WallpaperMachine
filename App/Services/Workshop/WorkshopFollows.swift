import Foundation
import Observation

/// The saved baseline is public Workshop membership. No credentials, subscriptions or automatic downloads.
@MainActor
@Observable
final class WorkshopFollows {
  struct Entry: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable { case author, collection }
    let kind: Kind
    let itemID: String
    let name: String
    let id: UUID
    fileprivate var members: [String]?
    fileprivate var checkedAt: Date?
    fileprivate(set) var unread = false
    /// Absent from older saves. Reordering or removing a collection member also sets
    /// unread, but must never be reported as a new item.
    fileprivate(set) var additions: Set<String>?

    var source: WorkshopSource {
      switch kind {
      case .author: .creator(id: itemID, name: name)
      case .collection: .collection(id: itemID, title: name)
      }
    }

    init?(_ source: WorkshopSource, name: String?) {
      switch source {
      case .creator(let value, _) where SteamWebSession.isSteamID(value):
        kind = .author
        itemID = value
      case .collection(let value, _) where !value.isEmpty && value.count <= 20
        && value.allSatisfy({ $0.isASCII && $0.isNumber }) && UInt64(value) != nil:
        kind = .collection
        itemID = value
      default: return nil
      }
      id = UUID()
      let title = (name ?? source.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      self.name = title.isEmpty ? itemID : String(title.prefix(kind == .author ? 256 : 512))
    }

    func matches(_ source: WorkshopSource) -> Bool {
      itemID == source.id && self.source.key == source.key
    }

    fileprivate mutating func record(_ current: [String], at date: Date) {
      checkedAt = date
      guard let before = members else {
        members = current
        return
      }
      guard current != before else { return }
      let ids = Set(current)
      // A second check before the person visits must keep earlier additions that
      // are still available, without counting duplicates or withdrawn items.
      var pending = ids.subtracting(before)
      if let additions { pending.formUnion(additions.intersection(ids)) }
      if kind == .collection || !pending.isEmpty {
        unread = true
      } else if additions != nil {
        unread = false
      }
      additions = pending.isEmpty ? nil : pending
      members = current
    }
  }

  private static let key = "WallpaperMachine.workshopFollows"
  private let defaults: UserDefaults
  private let service: WorkshopService
  private let now: @MainActor () -> Date
  private(set) var entries: [Entry]
  private(set) var checking = Set<UUID>()
  private(set) var failed = Set<UUID>()
  var hasUpdates: Bool { entries.contains(where: \.unread) }

  /// Keep the saved order within each group. A new check moves an updated source
  /// to the top without changing the order the person followed them in.
  var updatesFirst: [Entry] {
    guard hasUpdates else { return entries }
    return entries.filter(\.unread) + entries.filter { !$0.unread }
  }

  init(defaults: UserDefaults, service: WorkshopService, now: @escaping @MainActor () -> Date = Date.init) {
    self.defaults = defaults
    self.service = service
    self.now = now
    let data = defaults.data(forKey: Self.key)
    var seen = Set<String>()
    entries = (data.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []).filter {
      Entry($0.source, name: $0.name) != nil && seen.insert($0.kind.rawValue + $0.itemID).inserted
    }
  }

  func contains(_ source: WorkshopSource) -> Bool { entries.contains { $0.matches(source) } }

  @discardableResult
  func toggle(_ source: WorkshopSource, name: String?) -> Task<Void, Never>? {
    if let index = entries.firstIndex(where: { $0.matches(source) }) {
      let old = entries.remove(at: index)
      failed.remove(old.id)
      save()
      return nil
    }
    guard let entry = Entry(source, name: name) else { return nil }
    entries.append(entry)
    save()
    return check([entry.id])
  }

  /// Hand the additions to the source that opened so it can identify them on its tiles.
  @discardableResult
  func markRead(_ source: WorkshopSource) -> Set<String>? {
    guard let index = entries.firstIndex(where: { $0.matches(source) && $0.unread }) else { return nil }
    let additions = entries[index].additions
    entries[index].unread = false
    entries[index].additions = nil
    save()
    return additions
  }

  @discardableResult
  func refresh(ifDue: Bool) -> Task<Void, Never>? {
    let date = now()
    let due = entries.filter { entry in
      guard ifDue, let last = entry.checkedAt else { return true }
      return date.timeIntervalSince(last) >= WorkshopUpdateStore.checkInterval
    }
    return check(due.map(\.id))
  }

  private func check(_ ids: [UUID]) -> Task<Void, Never>? {
    let pending = ids.filter { checking.insert($0).inserted }
    guard !pending.isEmpty else { return nil }
    return Task { [weak self] in
      for id in pending {
        guard let self else { return }
        await self.checkOne(id)
      }
    }
  }

  private func checkOne(_ id: UUID) async {
    defer { checking.remove(id) }
    guard !Task.isCancelled, let entry = entries.first(where: { $0.id == id }) else { return }
    do {
      let members = try await service.followedItemIDs(entry.source)
      try Task.checkCancellation()
      // Removing and re-adding the same author or collection starts a new baseline.
      guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
      entries[index].record(members, at: now())
      failed.remove(id)
      save()
    } catch {
      // A failed automatic check must not send another request on every visit to Discover.
      guard !Task.isCancelled, let index = entries.firstIndex(where: { $0.id == id }) else { return }
      entries[index].checkedAt = now()
      failed.insert(id)
      save()
    }
  }

  private func save() {
    if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
  }
}
