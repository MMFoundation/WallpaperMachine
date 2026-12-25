import CoreFoundation
import Darwin
import Foundation

/// Allocates canonical portable display slots (`display-1`, `display-2`, …) from local display IDs
/// or CoreGraphics UUIDs and reorders slots so a primary display is always `display-1`.
struct PortableDisplaySlotAllocator {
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
        let stripped = stripTrailingRoleSuffix(from: trimmed)
        return String(stripped.prefix(maximumLength))
    }

    private static func stripTrailingRoleSuffix(from trimmed: String) -> String {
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
        let normalizedKey = sourceKey.lowercased()
        if let existing = existingSlot(for: normalizedKey) {
            return existing
        }
        let matched = findTarget(matching: sourceKey)
        let canonicalKey = (matched?.displayID ?? sourceKey).lowercased()
        if let existing = existingSlot(for: canonicalKey) {
            slotBySourceKey[normalizedKey] = existing.slotID
            return existing
        }
        return appendSlot(sourceKey: sourceKey, fallbackName: fallbackName, matched: matched)
    }

    private func existingSlot(for normalizedKey: String) -> (slotID: String, name: String)? {
        guard let slotID = slotBySourceKey[normalizedKey],
              let descriptor = descriptors.first(where: { $0.id == slotID })
        else {
            return nil
        }
        return (slotID, descriptor.name)
    }

    private func findTarget(matching sourceKey: String) -> SetupPackTargetDisplay? {
        targets.first { target in
            if target.displayID.caseInsensitiveCompare(sourceKey) == .orderedSame { return true }
            return target.displayUUID?.caseInsensitiveCompare(sourceKey) == .orderedSame
        }
    }

    private mutating func appendSlot(
        sourceKey: String,
        fallbackName: String,
        matched: SetupPackTargetDisplay?
    ) -> (slotID: String, name: String) {
        let slotID = "display-\(descriptors.count + 1)"
        let name = Self.cleanDisplayName(matched?.title ?? fallbackName, maximumLength: maximumTitleLength)
        let descriptor = SetupPackDisplayDescriptor(
            id: slotID,
            name: name,
            isPrimary: matched?.isPrimary ?? (sourceKey == "primary"),
            width: matched?.width,
            height: matched?.height
        )
        descriptors.append(descriptor)
        slotBySourceKey[sourceKey.lowercased()] = slotID
        slotBySourceKey[(matched?.displayID ?? sourceKey).lowercased()] = slotID
        if let uuid = matched?.displayUUID?.lowercased(), !uuid.isEmpty {
            slotBySourceKey[uuid] = slotID
        }
        return (slotID, name)
    }

    /// Re-numbers slots when needed so the primary display is always `display-1`, updating
    /// widget placements and layout assignments in place.
    mutating func canonicalizePrimaryFirst(
        widgets: inout [DesktopWidget],
        layouts: inout [WallpaperDisplayLayout]
    ) -> [SetupPackDisplayDescriptor] {
        guard descriptors.count > 1,
              let primaryIndex = descriptors.firstIndex(where: \.isPrimary),
              primaryIndex != 0
        else {
            return descriptors
        }
        let slotRemap = renumberPrimaryFirst(from: primaryIndex)
        widgets = widgets.map { Self.remapWidgetSlot($0, using: slotRemap) }
        layouts = layouts.map { Self.remapLayoutSlots($0, using: slotRemap) }
        return descriptors
    }

    private mutating func renumberPrimaryFirst(from primaryIndex: Int) -> [String: String] {
        var ordered = descriptors
        let primary = ordered.remove(at: primaryIndex)
        ordered.insert(primary, at: 0)
        var slotRemap: [String: String] = [:]
        descriptors = ordered.enumerated().map { index, descriptor in
            let newID = "display-\(index + 1)"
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
    let validateID: Bool
    private var byID: [String: SetupPackWorkshopItem] = [:]
    private var orderedIDs: [String] = []

    init(validateID: Bool = false) {
        self.validateID = validateID
    }

    mutating func register(_ rawID: String, title: String? = nil) {
        let id: String
        if validateID {
            guard let validated = SetupPackService.validatedWorkshopID(rawID) else { return }
            id = validated
        } else {
            id = rawID
        }
        if var existing = byID[id] {
            if existing.title == nil, let title {
                existing.title = title
                byID[id] = existing
            }
            return
        }
        byID[id] = SetupPackWorkshopItem(id: id, title: title)
        orderedIDs.append(id)
    }

    mutating func registerAll<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids { register(id) }
    }

    var items: [SetupPackWorkshopItem] {
        orderedIDs.compactMap { byID[$0] }
    }
}

struct PortableJSONTreeLimits {
    let maximumDepth: Int
    let maximumNodes: Int
    let oversizedError: () -> Error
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

    static func readRegularFile(
        at url: URL,
        maximumBytes: Int,
        unsafeFileError: () -> Error,
        invalidSizeError: () -> Error
    ) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw unsafeFileError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            throw unsafeFileError()
        }
        return try readBoundedBytes(from: handle, fileSize: status.st_size, maximumBytes: maximumBytes, invalidSizeError: invalidSizeError)
    }

    private static func readBoundedBytes(
        from handle: FileHandle,
        fileSize: off_t,
        maximumBytes: Int,
        invalidSizeError: () -> Error
    ) throws -> Data {
        guard fileSize > 0, fileSize <= Int64(maximumBytes),
              let data = try handle.read(upToCount: maximumBytes + 1),
              data.count <= maximumBytes
        else {
            throw invalidSizeError()
        }
        return data
    }

    static func validateJSONTree(_ node: Any, limits: PortableJSONTreeLimits) throws {
        var visited = 0
        try walkJSONNode(node, depth: 0, limits: limits, visited: &visited)
    }

    private static func walkJSONNode(
        _ node: Any,
        depth: Int,
        limits: PortableJSONTreeLimits,
        visited: inout Int
    ) throws {
        guard depth <= limits.maximumDepth else { throw limits.oversizedError() }
        visited += 1
        guard visited <= limits.maximumNodes else { throw limits.oversizedError() }
        try validateFiniteJSONNumber(node, oversizedError: limits.oversizedError)
        if let dictionary = node as? [String: Any] {
            try walkJSONSequence(dictionary.values, depth: depth + 1, limits: limits, visited: &visited)
        } else if let array = node as? [Any] {
            try walkJSONSequence(array, depth: depth + 1, limits: limits, visited: &visited)
        }
    }

    private static func walkJSONSequence<S: Sequence>(
        _ children: S,
        depth: Int,
        limits: PortableJSONTreeLimits,
        visited: inout Int
    ) throws {
        for child in children {
            try walkJSONNode(child, depth: depth, limits: limits, visited: &visited)
        }
    }

    private static func validateFiniteJSONNumber(_ node: Any, oversizedError: () -> Error) throws {
        guard let number = node as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else {
            return
        }
        guard number.doubleValue.isFinite else { throw oversizedError() }
    }

    static func sanitizePresetProperty(
        _ property: inout WallpaperPresetProperty,
        stripUserShortcuts: Bool
    ) -> (strippedPath: Bool, strippedShortcut: Bool) {
        var strippedPath = clearRetainedPath(&property)
        if clearFileOrDirectoryProperty(&property) { strippedPath = true }
        if clearUnsafeTextureProperty(&property) { strippedPath = true }
        let strippedShortcut = stripUserShortcuts ? clearUserShortcutProperty(&property) : false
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

    /// Remaps an incoming portable widget onto local displays; returns `nil` when `explicitMapping`
    /// explicitly maps the widget's source display to `nil` (Skip).
    static func remapImportedWidget(
        _ raw: DesktopWidget,
        clearImageAsset: Bool,
        explicitMapping: [String: String?],
        resolveTarget: (String) -> SetupPackTargetDisplay?
    ) -> DesktopWidget? {
        var widget = raw.clamped()
        if clearImageAsset { widget.imageAsset = nil }
        if case .spaces = widget.scope { widget.scope = .everywhere }
        guard case .display(let sourceID, _) = widget.placement else { return widget }
        guard let remapped = remappedPlacement(for: sourceID, explicitMapping: explicitMapping, resolveTarget: resolveTarget) else {
            return nil
        }
        widget.placement = remapped
        return widget
    }

    private static func remappedPlacement(
        for sourceID: String,
        explicitMapping: [String: String?],
        resolveTarget: (String) -> SetupPackTargetDisplay?
    ) -> DesktopWidget.Placement? {
        if let target = resolveTarget(sourceID) {
            return localWidgetPlacement(for: target)
        }
        if let explicit = explicitMapping[sourceID], explicit == nil {
            return nil
        }
        return .main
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

    static func referencedDisplays(
        base: [SetupPackDisplayDescriptor],
        layouts: [WallpaperDisplayLayout],
        widgets: [DesktopWidget],
        treatDisplayOneAsPrimary: Bool
    ) -> [SetupPackDisplayDescriptor] {
        var descriptors = base
        var seen = Set(descriptors.map(\.id))
        appendLayoutDisplays(from: layouts, treatDisplayOneAsPrimary: treatDisplayOneAsPrimary, seen: &seen, into: &descriptors)
        appendWidgetDisplays(from: widgets, treatDisplayOneAsPrimary: treatDisplayOneAsPrimary, seen: &seen, into: &descriptors)
        return descriptors
    }

    private static func isPrimarySlot(_ id: String, treatDisplayOneAsPrimary: Bool) -> Bool {
        if id == "primary" { return true }
        return treatDisplayOneAsPrimary && id == "display-1"
    }

    private static func appendLayoutDisplays(
        from layouts: [WallpaperDisplayLayout],
        treatDisplayOneAsPrimary: Bool,
        seen: inout Set<String>,
        into descriptors: inout [SetupPackDisplayDescriptor]
    ) {
        for assignment in layouts.flatMap(\.assignments) where seen.insert(assignment.displayID).inserted {
            descriptors.append(
                SetupPackDisplayDescriptor(
                    id: assignment.displayID,
                    name: assignment.displayTitle,
                    isPrimary: isPrimarySlot(assignment.displayID, treatDisplayOneAsPrimary: treatDisplayOneAsPrimary)
                )
            )
        }
    }

    private static func appendWidgetDisplays(
        from widgets: [DesktopWidget],
        treatDisplayOneAsPrimary: Bool,
        seen: inout Set<String>,
        into descriptors: inout [SetupPackDisplayDescriptor]
    ) {
        for widget in widgets {
            guard case .display(let id, let name) = widget.placement,
                  seen.insert(id).inserted
            else { continue }
            descriptors.append(
                SetupPackDisplayDescriptor(
                    id: id,
                    name: name.isEmpty ? id : name,
                    isPrimary: isPrimarySlot(id, treatDisplayOneAsPrimary: treatDisplayOneAsPrimary)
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
        try validateDisplayDimension(display.width, invalidError: rules.invalidResolutionError)
        try validateDisplayDimension(display.height, invalidError: rules.invalidResolutionError)
    }

    private static func validateDisplayDimension(_ value: Int?, invalidError: () -> Error) throws {
        if let value, !(1...32_768).contains(value) {
            throw invalidError()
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
