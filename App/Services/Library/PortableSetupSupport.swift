import CoreFoundation
import Darwin
import Foundation

/// Allocates canonical portable display slots (`display-1`, `display-2`, …) from local display IDs
/// or CoreGraphics UUIDs and reorders slots so a primary display is always `display-1`.
struct PortableDisplaySlotAllocator {
    private struct DisplaySource {
        let key: String
        let fallbackName: String
    }

    let targets: [SetupPackTargetDisplay]
    let maximumTitleLength: Int
    private(set) var descriptors: [SetupPackDisplayDescriptor] = []
    private var slotBySourceKey: [String: String] = [:]

    init(targets: [SetupPackTargetDisplay], maximumTitleLength: Int) {
        self.targets = targets
        self.maximumTitleLength = maximumTitleLength
    }

    static func cleanDisplayName(_ raw: String, maximumLength: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "Display") }
        let stripped = stripTrailingRoleSuffix(from: trimmed[...])
        return String(stripped.prefix(maximumLength))
    }

    private static func stripTrailingRoleSuffix(from slice: Substring) -> String {
        let trimmed = String(slice)
        guard trimmed.hasSuffix(")"),
              let open = trimmed.lastIndex(of: "("),
              open > trimmed.startIndex
        else {
            return trimmed
        }
        let prefix = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? trimmed : prefix
    }

    mutating func register(sourceKey: String, fallbackName: String) -> (slotID: String, name: String) {
        registerSource(DisplaySource(key: sourceKey, fallbackName: fallbackName))
    }

    private mutating func registerSource(_ source: DisplaySource) -> (slotID: String, name: String) {
        let normalizedKey = source.key.lowercased()
        if let existing = existingDescriptor(forKey: normalizedKey) {
            return (existing.id, existing.name)
        }
        let matched = findTarget(for: source)
        let canonicalKey = (matched?.displayID ?? source.key).lowercased()
        if let existing = existingDescriptor(forKey: canonicalKey) {
            slotBySourceKey[normalizedKey] = existing.id
            return (existing.id, existing.name)
        }
        let created = appendDescriptor(for: source, matched: matched)
        return (created.id, created.name)
    }

    private func existingDescriptor(forKey key: String) -> SetupPackDisplayDescriptor? {
        guard let slotID = slotBySourceKey[key] else { return nil }
        return descriptors.first { $0.id == slotID }
    }

    private func findTarget(for source: DisplaySource) -> SetupPackTargetDisplay? {
        targets.first { target in
            if target.displayID.caseInsensitiveCompare(source.key) == .orderedSame { return true }
            return target.displayUUID?.caseInsensitiveCompare(source.key) == .orderedSame
        }
    }

    private mutating func appendDescriptor(
        for source: DisplaySource,
        matched: SetupPackTargetDisplay?
    ) -> SetupPackDisplayDescriptor {
        let slotID = "display-\(descriptors.count + 1)"
        let name = Self.cleanDisplayName(matched?.title ?? source.fallbackName, maximumLength: maximumTitleLength)
        let descriptor = SetupPackDisplayDescriptor(
            id: slotID,
            name: name,
            isPrimary: matched?.isPrimary ?? (source.key == "primary"),
            width: matched?.width,
            height: matched?.height
        )
        descriptors.append(descriptor)
        slotBySourceKey[source.key.lowercased()] = slotID
        slotBySourceKey[(matched?.displayID ?? source.key).lowercased()] = slotID
        if let uuid = matched?.displayUUID?.lowercased(), !uuid.isEmpty {
            slotBySourceKey[uuid] = slotID
        }
        return descriptor
    }

    /// Re-numbers slots when needed so the primary display is always `display-1`, updating
    /// widget placements and layout assignments in place.
    mutating func canonicalizePrimaryFirst(
        widgets: inout [DesktopWidget],
        layouts: inout [WallpaperDisplayLayout]
    ) -> [SetupPackDisplayDescriptor] {
        guard descriptors.count > 1,
              let primaryPosition = descriptors.firstIndex(where: \.isPrimary),
              primaryPosition != 0
        else {
            return descriptors
        }
        let slotRemap = promotePrimaryDescriptor(from: descriptors, at: primaryPosition)
        slotBySourceKey = slotBySourceKey.mapValues { slotRemap[$0] ?? $0 }
        widgets = widgets.map { Self.remapWidgetSlot($0, using: slotRemap) }
        layouts = layouts.map { Self.remapLayoutSlots($0, using: slotRemap) }
        return descriptors
    }

    private mutating func promotePrimaryDescriptor(
        from current: [SetupPackDisplayDescriptor],
        at index: Array<SetupPackDisplayDescriptor>.Index
    ) -> [String: String] {
        var ordered = current
        let primary = ordered.remove(at: index)
        ordered.insert(primary, at: 0)
        var slotRemap: [String: String] = [:]
        descriptors = ordered.enumerated().map { offset, descriptor in
            let newID = "display-\(offset + 1)"
            slotRemap[descriptor.id] = newID
            return SetupPackDisplayDescriptor(
                id: newID,
                name: descriptor.name,
                isPrimary: descriptor.isPrimary,
                width: descriptor.width,
                height: descriptor.height
            )
        }
        return slotRemap
    }

    private static func remapWidgetSlot(_ widget: DesktopWidget, using remap: [String: String]) -> DesktopWidget {
        var updated = widget
        if case .display(let oldSlot, let name) = updated.placement, let newSlot = remap[oldSlot] {
            updated.placement = .display(uuid: newSlot, name: name)
        }
        return updated
    }

    private static func remapLayoutSlots(
        _ layout: WallpaperDisplayLayout,
        using remap: [String: String]
    ) -> WallpaperDisplayLayout {
        var updated = layout
        updated.assignments = layout.assignments.map { assignment in
            WallpaperDisplayAssignment(
                displayID: remap[assignment.displayID] ?? assignment.displayID,
                displayTitle: assignment.displayTitle,
                wallpaperID: assignment.wallpaperID
            )
        }
        return updated
    }
}

/// Count every referenced item once, including references only present in layouts, presets, or
/// other categories. Preview uses the same lists that were checked against the format limits.
struct ValidatedPortableSetup<Document> {
    let document: Document
    let importWarnings: [String]
    let workshopItems: [SetupPackWorkshopItem]
    let displays: [SetupPackDisplayDescriptor]
}

/// A local project may reserve a numeric library path without being the
/// Workshop wallpaper named by an incoming pack or sync snapshot.
struct PortableWorkshopInventory {
    private(set) var installed: [SetupPackWorkshopItem] = []
    private(set) var missing: [SetupPackWorkshopItem] = []
    private(set) var conflicts: [SetupPackWorkshopItem] = []

    init(_ items: [SetupPackWorkshopItem], occupied: Set<String>, verified: Set<String>) {
        for item in items {
            if !occupied.contains(item.id) {
                missing.append(item)
            } else if verified.contains(item.id) {
                installed.append(item)
            } else {
                conflicts.append(item)
            }
        }
    }

    static var conflictNote: String {
        String(localized: "Local wallpapers use some of these Workshop IDs. Their downloads and settings are skipped.")
    }
}

/// Filter before display remapping. Dropping the last wallpaper from a scope
/// must drop that widget, never widen its scope to every wallpaper.
struct PortableWallpaperConflicts {
    let ids: Set<String>

    func widget(_ widget: DesktopWidget) -> DesktopWidget? {
        guard case .wallpapers(let scope) = widget.scope else { return widget }
        let remaining = scope.filter { !ids.contains($0) }
        guard !remaining.isEmpty else { return nil }
        var result = widget
        result.scope = .wallpapers(remaining)
        return result
    }

    func layout(_ layout: WallpaperDisplayLayout) -> WallpaperDisplayLayout? {
        var result = layout
        result.assignments.removeAll { ids.contains($0.wallpaperID) }
        return result.assignments.isEmpty ? nil : result
    }
}

/// Ordered deduplicating collector of Workshop item descriptors referenced across setup records.
struct PortableWorkshopCollector {
    enum ValidationMode {
        case prevalidated
        case validateWorkshopID
    }

    let mode: ValidationMode
    private var byID: [String: SetupPackWorkshopItem] = [:]
    private var orderedIDs: [String] = []

    init(mode: ValidationMode = .prevalidated) {
        self.mode = mode
    }

    mutating func registerItem(_ item: SetupPackWorkshopItem) {
        guard let id = resolvedID(for: item) else { return }
        guard var existing = byID[id] else {
            byID[id] = SetupPackWorkshopItem(id: id, title: item.title)
            orderedIDs.append(id)
            return
        }
        if existing.title == nil, let title = item.title {
            existing.title = title
            byID[id] = existing
        }
    }

    mutating func registerAll<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids {
            registerItem(SetupPackWorkshopItem(id: id, title: nil))
        }
    }

    private func resolvedID(for item: SetupPackWorkshopItem) -> String? {
        switch mode {
        case .prevalidated:
            return item.id
        case .validateWorkshopID:
            return SetupPackService.validatedWorkshopID(item.id)
        }
    }

    var items: [SetupPackWorkshopItem] {
        orderedIDs.compactMap { byID[$0] }
    }
}

enum PortablePresetSanitizationPolicy {
    case setupPack
    case syncSnapshot
}

struct PortableFileReadRules {
    let maximumBytes: Int
    let unsafeFileError: () -> Error
    let invalidSizeError: () -> Error
}

struct PortableJSONTreeLimits {
    let maximumDepth: Int
    let maximumNodes: Int
    let oversizedError: () -> Error
}

/// An explicit picker choice takes precedence over an automatic suggestion. A stored nil
/// means Skip, while an absent key keeps the suggested destination.
struct PortableDisplayMapping {
    private let primarySource: String?
    private let targets: [String: SetupPackTargetDisplay]
    private let suggested: [String: String]
    private let chosen: [String: String?]

    init(
        sources: [SetupPackDisplayDescriptor], targets: [SetupPackTargetDisplay],
        suggested: [String: String], chosen: [String: String?] = [:]
    ) {
        primarySource = sources.first(where: \.isPrimary)?.id
        self.targets = Dictionary(targets.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        self.suggested = suggested
        self.chosen = chosen
    }

    func target(for source: String) -> SetupPackTargetDisplay? {
        let id = chosen[source] ?? suggested[source]
        return id.flatMap { targets[$0] }
    }

    func priority(for source: String) -> Int {
        if chosen[source] != nil { return 2 }
        return source == primarySource ? 1 : 0
    }
}

struct PortableDisplayReferenceQuery {
    let base: [SetupPackDisplayDescriptor]
    let layouts: [WallpaperDisplayLayout]
    let widgets: [DesktopWidget]
    let treatDisplayOneAsPrimary: Bool

    func isPrimarySlot(_ slotID: String) -> Bool {
        if slotID == "primary" { return true }
        return treatDisplayOneAsPrimary && slotID == "display-1"
    }
}

struct PortableDisplayValidationRules {
    let maximumCount: Int
    let maximumTitleLength: Int
    let oversizedError: () -> Error
    let invalidEntryError: () -> Error
    let invalidResolutionError: () -> Error
}

struct PortableWorkshopValidationRules {
    let maximumCount: Int
    let maximumTitleLength: Int
    let oversizedError: () -> Error
    let invalidIDError: () -> Error
    let invalidTitleError: () -> Error
}

/// Shared file-safety, JSON tree validation, sanitization, and display-remapping primitives used
/// by both `.wmpack` setup packs (`SetupPackService`) and sync snapshots (`SyncFolderService`).
enum PortableSetupCodec {
    private struct JSONWalkState {
        var depth = 0
        var visited = 0

        func childState() -> JSONWalkState {
            JSONWalkState(depth: depth + 1, visited: visited)
        }
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func contains(_ child: URL, in parent: URL) -> Bool {
        child.path == parent.path || child.path.hasPrefix(parent.path + "/")
    }

    static func readRegularFile(at url: URL, rules: PortableFileReadRules) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw rules.unsafeFileError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            throw rules.unsafeFileError()
        }
        return try readBoundedBytes(from: handle, status: status, rules: rules)
    }

    private static func readBoundedBytes(
        from handle: FileHandle,
        status: stat,
        rules: PortableFileReadRules
    ) throws -> Data {
        guard status.st_size > 0, status.st_size <= Int64(rules.maximumBytes),
              let data = try handle.read(upToCount: rules.maximumBytes + 1),
              data.count <= rules.maximumBytes
        else {
            throw rules.invalidSizeError()
        }
        return data
    }

    static func validateJSONTree(_ node: Any, limits: PortableJSONTreeLimits) throws {
        var state = JSONWalkState()
        try walkJSONNode(node, limits: limits, state: &state)
    }

    private static func walkJSONNode(
        _ node: Any,
        limits: PortableJSONTreeLimits,
        state: inout JSONWalkState
    ) throws {
        guard state.depth <= limits.maximumDepth else { throw limits.oversizedError() }
        state.visited += 1
        guard state.visited <= limits.maximumNodes else { throw limits.oversizedError() }
        try validateFiniteJSONNumber(node, limits: limits)
        if let dictionary = node as? [String: Any] {
            try walkJSONSequence(dictionary.values, limits: limits, state: &state)
        } else if let array = node as? [Any] {
            try walkJSONSequence(array, limits: limits, state: &state)
        }
    }

    private static func walkJSONSequence<S: Sequence>(
        _ children: S,
        limits: PortableJSONTreeLimits,
        state: inout JSONWalkState
    ) throws {
        var nextState = state.childState()
        for child in children {
            nextState.visited = state.visited
            try walkJSONNode(child, limits: limits, state: &nextState)
            state.visited = nextState.visited
        }
    }

    private static func validateFiniteJSONNumber(_ node: Any, limits: PortableJSONTreeLimits) throws {
        guard let number = node as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else {
            return
        }
        guard number.doubleValue.isFinite else { throw limits.oversizedError() }
    }

    static func sanitizePresetProperty(
        _ property: inout WallpaperPresetProperty,
        policy: PortablePresetSanitizationPolicy
    ) -> (strippedPath: Bool, strippedShortcut: Bool) {
        var strippedPath = clearRetainedPath(&property)
        if clearFileOrDirectoryProperty(&property) { strippedPath = true }
        if clearUnsafeTextureProperty(&property) { strippedPath = true }
        let strippedShortcut = clearUserShortcutProperty(&property, policy: policy)
        return (strippedPath, strippedShortcut)
    }

    private static func clearRetainedPath(_ property: inout WallpaperPresetProperty) -> Bool {
        guard property.retainedPath != nil else { return false }
        property.retainedPath = nil
        return true
    }

    private static func clearFileOrDirectoryProperty(_ property: inout WallpaperPresetProperty) -> Bool {
        let isPathKind = property.kind == "file" || property.kind == "directory"
        guard isPathKind else { return false }
        guard hasNonEmptyPropertyValue(property.value) else { return false }
        property.usesDefault = true
        property.value = .empty
        return true
    }

    private static func hasNonEmptyPropertyValue(_ value: WallpaperPresetValue) -> Bool {
        if value == .empty { return false }
        return value != .string("")
    }

    private static func clearUnsafeTextureProperty(_ property: inout WallpaperPresetProperty) -> Bool {
        guard property.kind == "texture",
              case .string(let path) = property.value,
              WallpaperPresetStore.looksLikeLocalOrUnsafePath(path)
        else {
            return false
        }
        property.usesDefault = true
        property.value = .string("")
        return true
    }

    /// Match binding prefixes even for stale or malformed targets.
    static func isUserShortcutBindingValue(_ raw: String) -> Bool {
        if UserShortcutTarget(rawValue: raw) != nil { return true }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix(UserShortcutTarget.applicationPrefix)
            || lowered.hasPrefix(UserShortcutTarget.shortcutPrefix)
    }

    /// Only combo properties can launch custom actions. Sync snapshots additionally exclude
    /// binding-like strings in all other properties, including free-form text.
    static func clearUserShortcutProperty(
        _ property: inout WallpaperPresetProperty,
        policy: PortablePresetSanitizationPolicy
    ) -> Bool {
        guard policy == .syncSnapshot || property.kind == "combo",
              case .string(let raw) = property.value, isUserShortcutBindingValue(raw)
        else {
            return false
        }
        property.usesDefault = true
        property.value = .string("")
        return true
    }

    /// Widgets match the screen UUID. A renderer display selector can leave the imported
    /// widget invisible, so skip any destination without a usable placement.
    static func remapImportedWidget(_ raw: DesktopWidget, mapping: PortableDisplayMapping) -> DesktopWidget? {
        var widget = raw.clamped()
        widget.imageAsset = nil
        if case .spaces = widget.scope { widget.scope = .everywhere }
        guard case .display(let sourceID, _) = widget.placement else { return widget }
        guard let target = mapping.target(for: sourceID) else { return nil }
        if let uuid = target.displayUUID, !uuid.isEmpty {
            widget.placement = .display(uuid: uuid, name: target.title)
        } else if target.isPrimary {
            widget.placement = .main
        } else {
            return nil
        }
        return widget
    }

    static func remapLayoutAssignments(
        _ assignments: [WallpaperDisplayAssignment], mapping: PortableDisplayMapping
    ) -> [WallpaperDisplayAssignment] {
        var remapped: [WallpaperDisplayAssignment] = []
        var owners: [String: (index: Int, priority: Int)] = [:]
        for assignment in assignments {
            guard let target = mapping.target(for: assignment.displayID) else { continue }
            let priority = mapping.priority(for: assignment.displayID)
            let previous = owners[target.displayID]
            if let previous, previous.priority >= priority { continue }
            let replacement = WallpaperDisplayAssignment(
                displayID: target.displayID, displayTitle: target.title, wallpaperID: assignment.wallpaperID
            )
            let index = previous?.index ?? remapped.endIndex
            owners[target.displayID] = (index, priority)
            if previous == nil {
                remapped.append(replacement)
            } else {
                remapped[index] = replacement
            }
        }
        return remapped
    }

    static func referencedDisplays(_ query: PortableDisplayReferenceQuery) -> [SetupPackDisplayDescriptor] {
        var descriptors = query.base
        var seen = Set(descriptors.map(\.id))
        appendLayoutDisplays(from: query, seen: &seen, into: &descriptors)
        appendWidgetDisplays(from: query, seen: &seen, into: &descriptors)
        return descriptors
    }

    private static func appendLayoutDisplays(
        from query: PortableDisplayReferenceQuery,
        seen: inout Set<String>,
        into descriptors: inout [SetupPackDisplayDescriptor]
    ) {
        for assignment in query.layouts.flatMap(\.assignments) where seen.insert(assignment.displayID).inserted {
            descriptors.append(
                SetupPackDisplayDescriptor(
                    id: assignment.displayID,
                    name: assignment.displayTitle,
                    isPrimary: query.isPrimarySlot(assignment.displayID)
                )
            )
        }
    }

    private static func appendWidgetDisplays(
        from query: PortableDisplayReferenceQuery,
        seen: inout Set<String>,
        into descriptors: inout [SetupPackDisplayDescriptor]
    ) {
        for widget in query.widgets {
            guard case .display(let id, let name) = widget.placement,
                  seen.insert(id).inserted
            else { continue }
            descriptors.append(
                SetupPackDisplayDescriptor(
                    id: id,
                    name: name.isEmpty ? id : name,
                    isPrimary: query.isPrimarySlot(id)
                )
            )
        }
    }

    static func validateDisplayDescriptors(
        _ displays: [SetupPackDisplayDescriptor],
        rules: PortableDisplayValidationRules
    ) throws {
        guard displays.count <= rules.maximumCount else { throw rules.oversizedError() }
        var seenDisplayIDs = Set<String>()
        for display in displays {
            try validateSingleDisplayDescriptor(display, rules: rules, seenDisplayIDs: &seenDisplayIDs)
        }
    }

    private static func validateSingleDisplayDescriptor(
        _ display: SetupPackDisplayDescriptor,
        rules: PortableDisplayValidationRules,
        seenDisplayIDs: inout Set<String>
    ) throws {
        guard SetupPackService.isSafeDisplaySlotID(display.id),
              seenDisplayIDs.insert(display.id).inserted,
              SetupPackService.isSafeTitle(display.name, limit: rules.maximumTitleLength)
        else {
            throw rules.invalidEntryError()
        }
        try validateDisplayBounds(of: display, rules: rules)
    }

    private static func validateDisplayBounds(
        of display: SetupPackDisplayDescriptor,
        rules: PortableDisplayValidationRules
    ) throws {
        let validRange = 1...32_768
        if let width = display.width, !validRange.contains(width) {
            throw rules.invalidResolutionError()
        }
        if let height = display.height, !validRange.contains(height) {
            throw rules.invalidResolutionError()
        }
    }

    static func validateWorkshopItems(
        _ items: [SetupPackWorkshopItem],
        rules: PortableWorkshopValidationRules
    ) throws {
        guard items.count <= rules.maximumCount else { throw rules.oversizedError() }
        var seenWorkshopIDs = Set<String>()
        for item in items {
            try validateSingleWorkshopItem(item, rules: rules, seenWorkshopIDs: &seenWorkshopIDs)
        }
    }

    private static func validateSingleWorkshopItem(
        _ item: SetupPackWorkshopItem,
        rules: PortableWorkshopValidationRules,
        seenWorkshopIDs: inout Set<String>
    ) throws {
        guard SetupPackService.validatedWorkshopID(item.id) != nil,
              seenWorkshopIDs.insert(item.id).inserted
        else {
            throw rules.invalidIDError()
        }
        if let title = item.title, !SetupPackService.isSafeTitle(title, limit: rules.maximumTitleLength) {
            throw rules.invalidTitleError()
        }
    }
}
