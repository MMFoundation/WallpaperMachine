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
        // Strip renderer's trailing `(id - Role)` suffix so exported display names stay clean.
        if trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open > trimmed.startIndex {
            let prefix = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return String(prefix.prefix(maximumLength)) }
        }
        return String(trimmed.prefix(maximumLength))
    }

    mutating func register(sourceKey: String, fallbackName: String) -> (slotID: String, name: String) {
        let normalizedKey = sourceKey.lowercased()
        if let existing = slotBySourceKey[normalizedKey],
           let descriptor = descriptors.first(where: { $0.id == existing })
        {
            return (existing, descriptor.name)
        }
        let matched = targets.first { target in
            target.displayID.caseInsensitiveCompare(sourceKey) == .orderedSame
                || (target.displayUUID?.caseInsensitiveCompare(sourceKey) == .orderedSame)
        }
        let canonicalKey = (matched?.displayID ?? sourceKey).lowercased()
        if let existing = slotBySourceKey[canonicalKey],
           let descriptor = descriptors.first(where: { $0.id == existing })
        {
            slotBySourceKey[normalizedKey] = existing
            return (existing, descriptor.name)
        }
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
        slotBySourceKey[normalizedKey] = slotID
        slotBySourceKey[canonicalKey] = slotID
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
        widgets = widgets.map { widget in
            var updated = widget
            if case .display(let oldSlot, let name) = updated.placement,
               let newSlot = slotRemap[oldSlot]
            {
                updated.placement = .display(uuid: newSlot, name: name)
            }
            return updated
        }
        layouts = layouts.map { layout in
            var updated = layout
            updated.assignments = layout.assignments.map { assignment in
                WallpaperDisplayAssignment(
                    displayID: slotRemap[assignment.displayID] ?? assignment.displayID,
                    displayTitle: assignment.displayTitle,
                    wallpaperID: assignment.wallpaperID
                )
            }
            return updated
        }
        return descriptors
    }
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
        guard fstat(descriptor, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFREG
        else {
            throw unsafeFileError()
        }
        guard status.st_size > 0, status.st_size <= Int64(maximumBytes),
              let data = try handle.read(upToCount: maximumBytes + 1),
              data.count <= maximumBytes
        else {
            throw invalidSizeError()
        }
        return data
    }

    static func validateJSONTree(
        _ node: Any,
        depth: Int = 0,
        maximumDepth: Int,
        maximumNodes: Int,
        visited: inout Int,
        oversizedError: () -> Error
    ) throws {
        guard depth <= maximumDepth else { throw oversizedError() }
        visited += 1
        guard visited <= maximumNodes else { throw oversizedError() }
        if let number = node as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            guard number.doubleValue.isFinite else { throw oversizedError() }
        } else if let dictionary = node as? [String: Any] {
            for value in dictionary.values {
                try validateJSONTree(
                    value, depth: depth + 1, maximumDepth: maximumDepth,
                    maximumNodes: maximumNodes, visited: &visited, oversizedError: oversizedError
                )
            }
        } else if let array = node as? [Any] {
            for element in array {
                try validateJSONTree(
                    element, depth: depth + 1, maximumDepth: maximumDepth,
                    maximumNodes: maximumNodes, visited: &visited, oversizedError: oversizedError
                )
            }
        }
    }

    static func sanitizePresetProperty(
        _ property: inout WallpaperPresetProperty,
        stripUserShortcuts: Bool
    ) -> (strippedPath: Bool, strippedShortcut: Bool) {
        var strippedPath = false
        var strippedShortcut = false
        if property.retainedPath != nil {
            property.retainedPath = nil
            strippedPath = true
        }
        if property.kind == "file" || property.kind == "directory" {
            if !property.usesDefault && property.value != .empty && property.value != .string("") {
                property.usesDefault = true
                property.value = .empty
                strippedPath = true
            } else if property.usesDefault, case .string(let s) = property.value, !s.isEmpty {
                property.value = .empty
            }
        } else if property.kind == "texture", case .string(let path) = property.value,
                  WallpaperPresetStore.looksLikeLocalOrUnsafePath(path)
        {
            property.usesDefault = true
            property.value = .string("")
            strippedPath = true
        }
        if stripUserShortcuts, case .string(let raw) = property.value,
           SyncFolderService.isUserShortcutBindingValue(raw)
        {
            property.usesDefault = true
            property.value = .string("")
            strippedShortcut = true
        }
        return (strippedPath, strippedShortcut)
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
        if case .spaces = widget.scope {
            widget.scope = .everywhere
        }
        if case .display(let sourceID, _) = widget.placement {
            if let target = resolveTarget(sourceID) {
                widget.placement = localWidgetPlacement(for: target)
            } else if let explicit = explicitMapping[sourceID], explicit == nil {
                return nil
            } else {
                widget.placement = .main
            }
        }
        return widget
    }

    static func localWidgetPlacement(for target: SetupPackTargetDisplay) -> DesktopWidget.Placement {
        if let uuid = target.displayUUID, !uuid.isEmpty {
            return .display(uuid: uuid, name: target.title)
        }
        if target.isPrimary {
            return .main
        }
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
        func isPrimarySlot(_ id: String) -> Bool {
            id == "primary" || (treatDisplayOneAsPrimary && id == "display-1")
        }
        for layout in layouts {
            for assignment in layout.assignments where seen.insert(assignment.displayID).inserted {
                descriptors.append(
                    SetupPackDisplayDescriptor(
                        id: assignment.displayID,
                        name: assignment.displayTitle,
                        isPrimary: isPrimarySlot(assignment.displayID)
                    )
                )
            }
        }
        for widget in widgets {
            if case .display(let id, let name) = widget.placement, seen.insert(id).inserted {
                descriptors.append(
                    SetupPackDisplayDescriptor(
                        id: id,
                        name: name.isEmpty ? id : name,
                        isPrimary: isPrimarySlot(id)
                    )
                )
            }
        }
        return descriptors
    }

    static func validateDisplayDescriptors(
        _ displays: [SetupPackDisplayDescriptor],
        maximumCount: Int,
        maximumTitleLength: Int,
        oversizedError: () -> Error,
        invalidEntryError: () -> Error,
        invalidResolutionError: () -> Error
    ) throws {
        guard displays.count <= maximumCount else { throw oversizedError() }
        var seenDisplayIDs = Set<String>()
        for display in displays {
            guard SetupPackService.isSafeDisplaySlotID(display.id),
                  seenDisplayIDs.insert(display.id).inserted,
                  SetupPackService.isSafeTitle(display.name, limit: maximumTitleLength)
            else {
                throw invalidEntryError()
            }
            if let width = display.width, !(1...32_768).contains(width) {
                throw invalidResolutionError()
            }
            if let height = display.height, !(1...32_768).contains(height) {
                throw invalidResolutionError()
            }
        }
    }

    static func validateWorkshopItems(
        _ items: [SetupPackWorkshopItem],
        maximumCount: Int,
        maximumTitleLength: Int,
        oversizedError: () -> Error,
        invalidIDError: () -> Error,
        invalidTitleError: () -> Error
    ) throws {
        guard items.count <= maximumCount else { throw oversizedError() }
        var seenWorkshopIDs = Set<String>()
        for item in items {
            guard SetupPackService.validatedWorkshopID(item.id) != nil,
                  seenWorkshopIDs.insert(item.id).inserted
            else {
                throw invalidIDError()
            }
            if let title = item.title, !SetupPackService.isSafeTitle(title, limit: maximumTitleLength) {
                throw invalidTitleError()
            }
        }
    }
}
