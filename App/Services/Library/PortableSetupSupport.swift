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

struct PortableWidgetRemapOptions {
    let clearImageAsset: Bool
    let explicitMapping: [String: String?]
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
        let strippedShortcut = policy == .syncSnapshot ? clearUserShortcutProperty(&property) : false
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
        if property.usesDefault {
            if case .string(let raw) = property.value, !raw.isEmpty { property.value = .empty }
            return false
        }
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

    private static func clearUserShortcutProperty(_ property: inout WallpaperPresetProperty) -> Bool {
        guard case .string(let raw) = property.value,
              SyncFolderService.isUserShortcutBindingValue(raw)
        else {
            return false
        }
        property.usesDefault = true
        property.value = .string("")
        return true
    }

    /// Remaps an incoming portable widget onto local displays; returns `nil` when `options.explicitMapping`
    /// explicitly maps the widget's source display to `nil` (Skip).
    static func remapImportedWidget(
        _ raw: DesktopWidget,
        options: PortableWidgetRemapOptions,
        resolveTarget: (String) -> SetupPackTargetDisplay?
    ) -> DesktopWidget? {
        var widget = raw.clamped()
        if options.clearImageAsset { widget.imageAsset = nil }
        if case .spaces = widget.scope { widget.scope = .everywhere }
        guard case .display(let sourceID, _) = widget.placement else { return widget }
        if let target = resolveTarget(sourceID) {
            widget.placement = localWidgetPlacement(for: target)
            return widget
        }
        if let explicit = options.explicitMapping[sourceID], explicit == nil {
            return nil
        }
        widget.placement = .main
        return widget
    }

    static func localWidgetPlacement(for target: SetupPackTargetDisplay) -> DesktopWidget.Placement {
        if let uuid = target.displayUUID, !uuid.isEmpty {
            return .display(uuid: uuid, name: target.title)
        }
        if target.isPrimary { return .main }
        return .display(uuid: target.displayID, name: target.title)
    }

    static func remapLayoutAssignments(
        _ assignments: [WallpaperDisplayAssignment],
        resolveTarget: (String) -> SetupPackTargetDisplay?
    ) -> [WallpaperDisplayAssignment] {
        var remapped: [WallpaperDisplayAssignment] = []
        var seenTargets = Set<String>()
        for assignment in assignments {
            guard let target = resolveTarget(assignment.displayID),
                  seenTargets.insert(target.displayID).inserted
            else { continue }
            remapped.append(
                WallpaperDisplayAssignment(
                    displayID: target.displayID,
                    displayTitle: target.title,
                    wallpaperID: assignment.wallpaperID
                )
            )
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
