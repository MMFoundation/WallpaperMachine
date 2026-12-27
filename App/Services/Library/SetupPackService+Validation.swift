import Foundation

extension SetupPackService {
    enum NoteContext { case export, importPreview }

    /// Parses and strictly validates raw `.wmpack` bytes. Rejects oversized files, malformed UTF-8,
    /// deeply nested JSON, unknown top-level keys, unsupported schema versions, non-numeric Workshop
    /// IDs, path traversal, binary preset attachments and local image widget references.
    func parseAndValidate(data: Data) throws -> (document: SetupPackDocument, importWarnings: [String]) {
        let validated = try validatedContents(data: data)
        return (validated.document, validated.importWarnings)
    }

    func validatedContents(data: Data) throws -> ValidatedPortableSetup<SetupPackDocument> {
        try validateRawPackBytes(data)
        var document = try decodeSetupPackDocument(from: data)
        try validateDocumentHeader(document)
        try PortableSetupCodec.validateWorkshopItems(document.workshopItems, rules: workshopValidationRules())
        try PortableSetupCodec.validateDisplayDescriptors(document.displays, rules: displayValidationRules())
        try validateParsedPresets(in: &document)
        let downgraded = try validateParsedWidgets(&document.widgets)
        try validateParsedLayouts(document.layouts)
        let items = Self.allReferencedWorkshopItems(in: document)
        let displays = Self.allReferencedDisplays(in: document)
        guard items.count <= limits.maximumWorkshopItems, displays.count <= limits.maximumDisplays
        else { throw oversizedElementsError() }
        return ValidatedPortableSetup(
            document: document, importWarnings: Self.spaceWidgetImportWarnings(downgradedCount: downgraded),
            workshopItems: items, displays: displays
        )
    }

    private func workshopValidationRules() -> PortableWorkshopValidationRules {
        PortableWorkshopValidationRules(
            maximumCount: limits.maximumWorkshopItems,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedElementsError,
            invalidIDError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid or duplicate Workshop ID.")) },
            invalidTitleError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid wallpaper title.")) }
        )
    }

    private func displayValidationRules() -> PortableDisplayValidationRules {
        PortableDisplayValidationRules(
            maximumCount: limits.maximumDisplays,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedElementsError,
            invalidEntryError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid display entry.")) },
            invalidResolutionError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid display resolution.")) }
        )
    }

    private static func spaceWidgetImportWarnings(downgradedCount: Int) -> [String] {
        guard downgradedCount > 0 else { return [] }
        return [
            String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."),
        ]
    }

    func readRegularFile(at url: URL) throws -> Data {
        let rules = PortableFileReadRules(
            maximumBytes: limits.maximumFileBytes,
            unsafeFileError: {
                SetupPackFailure(message: String(localized: "Choose a regular .wmpack file, not a symbolic link or folder."))
            },
            invalidSizeError: {
                SetupPackFailure(message: String(localized: "This setup pack is empty or exceeds the 2 MB size limit."))
            }
        )
        return try PortableSetupCodec.readRegularFile(at: url, rules: rules)
    }

    private func validateRawPackBytes(_ data: Data) throws {
        try validateUTF8PackData(data)
        try validateJSONDepth(data, maximumDepth: limits.maximumJSONDepth)
        let rootObject = try decodeRootJSONObject(from: data)
        guard Set(rootObject.keys).isSubset(of: Self.allowedTopLevelKeys) else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains unsupported fields and was rejected.")
            )
        }
        let treeLimits = PortableJSONTreeLimits(
            maximumDepth: limits.maximumJSONDepth,
            maximumNodes: limits.maximumJSONNodes,
            oversizedError: oversizedElementsError
        )
        try PortableSetupCodec.validateJSONTree(rootObject, limits: treeLimits)
    }

    private func validateUTF8PackData(_ data: Data) throws {
        guard !data.isEmpty, data.count <= limits.maximumFileBytes else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack is empty or exceeds the 2 MB size limit.")
            )
        }
        guard let utf8 = String(data: data, encoding: .utf8), !utf8.contains("\0") else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack is not valid UTF-8 text.")
            )
        }
    }

    private func decodeRootJSONObject(from data: Data) throws -> [String: Any] {
        guard let rawJSON = try? JSONSerialization.jsonObject(with: data, options: []),
              let rootObject = rawJSON as? [String: Any]
        else {
            throw SetupPackFailure(
                message: String(localized: "This file is not a valid WallpaperMachine setup pack.")
            )
        }
        return rootObject
    }

    private func decodeSetupPackDocument(from data: Data) throws -> SetupPackDocument {
        do {
            return try PortableSetupCodec.makeDecoder().decode(SetupPackDocument.self, from: data)
        } catch {
            throw SetupPackFailure(
                message: String(localized: "This file is not a supported WallpaperMachine setup pack.")
            )
        }
    }

    private func validateDocumentHeader(_ document: SetupPackDocument) throws {
        guard document.format == SetupPackDocument.formatIdentifier,
              document.version == SetupPackDocument.currentVersion,
              document.createdAt.timeIntervalSince1970.isFinite
        else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack version is not supported.")
            )
        }
        if let name = document.name, !Self.isSafeTitle(name, limit: limits.maximumNameLength) {
            throw SetupPackFailure(message: String(localized: "This setup pack contains an invalid name."))
        }
    }

    private func validateParsedPresets(in document: inout SetupPackDocument) throws {
        guard document.presets.count <= limits.maximumPresets else { throw oversizedElementsError() }
        var seenPresetIDs = Set<String>()
        var cleared = 0
        for index in document.presets.indices {
            try Self.validateSingleParsedPreset(document.presets[index], seenPresetIDs: &seenPresetIDs)
            cleared += Self.clearLegacyBindings(in: &document.presets[index].preset)
        }
        if cleared > 0 {
            var summary = document.sanitization ?? SetupPackSanitizationSummary()
            summary.strippedUserShortcutBindings = cleared
            document.sanitization = summary
        }
    }

    /// Older packs could carry a custom app or Shortcut. Keep their other settings.
    private static func clearLegacyBindings(in preset: inout WallpaperPropertyPreset) -> Int {
        var cleared = 0
        for index in preset.properties.indices {
            if PortableSetupCodec.clearUserShortcutProperty(&preset.properties[index], policy: .setupPack) {
                cleared += 1
            }
        }
        return cleared
    }

    private static func validateSingleParsedPreset(
        _ presetDoc: WallpaperPresetDocument,
        seenPresetIDs: inout Set<String>
    ) throws {
        guard presetDoc.version == WallpaperPresetDocument.currentVersion,
              presetDoc.assets.isEmpty,
              validatedWorkshopID(presetDoc.preset.wallpaperID) != nil,
              seenPresetIDs.insert(presetDoc.preset.id.lowercased()).inserted,
              (try? WallpaperPresetStore.validatePortableStructure(presetDoc.preset)) != nil
        else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains an invalid or non-portable property preset.")
            )
        }
    }

    private func validateParsedWidgets(_ widgets: inout [DesktopWidget]) throws -> Int {
        guard widgets.count <= limits.maximumWidgets else { throw oversizedElementsError() }
        var seenWidgetIDs = Set<String>()
        var downgraded = 0
        for index in widgets.indices {
            if try Self.validateSingleParsedWidget(&widgets[index], seenWidgetIDs: &seenWidgetIDs) {
                downgraded += 1
            }
        }
        return downgraded
    }

    private static func validateSingleParsedWidget(
        _ widget: inout DesktopWidget,
        seenWidgetIDs: inout Set<String>
    ) throws -> Bool {
        guard widget.isValid,
              seenWidgetIDs.insert(widget.id.lowercased()).inserted,
              widget.kind != .image,
              widget.imageAsset == nil
        else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains an invalid or non-portable desktop widget.")
            )
        }
        try validateParsedWidgetPlacement(widget.placement)
        return try validateParsedWidgetScope(&widget)
    }

    private static func validateParsedWidgetPlacement(_ placement: DesktopWidget.Placement) throws {
        guard case .display(let uuid, let name) = placement else { return }
        guard isSafeDisplaySlotID(uuid),
              !name.contains("\0"),
              !name.contains(where: \.isNewline)
        else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains an invalid display reference in a widget.")
            )
        }
    }

    private static func validateParsedWidgetScope(_ widget: inout DesktopWidget) throws -> Bool {
        switch widget.scope {
        case .everywhere:
            return false
        case .wallpapers(let ids):
            guard ids.allSatisfy({ validatedWorkshopID($0) != nil }) else {
                throw SetupPackFailure(
                    message: String(localized: "This setup pack contains an invalid Workshop ID in a widget scope.")
                )
            }
            return false
        case .spaces:
            widget.scope = .everywhere
            return true
        }
    }

    private func validateParsedLayouts(_ layouts: [WallpaperDisplayLayout]) throws {
        guard layouts.count <= limits.maximumLayouts else { throw oversizedElementsError() }
        var seenLayoutIDs = Set<String>()
        for layout in layouts {
            try validateSingleParsedLayout(layout, seenLayoutIDs: &seenLayoutIDs)
        }
    }

    private func validateSingleParsedLayout(
        _ layout: WallpaperDisplayLayout,
        seenLayoutIDs: inout Set<String>
    ) throws {
        guard Self.isValidLayoutRecord(layout, maxNameLength: limits.maximumNameLength, seenLayoutIDs: &seenLayoutIDs) else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains an invalid display layout.")
            )
        }
        for assignment in layout.assignments {
            try validateParsedLayoutAssignment(assignment)
        }
    }

    private static func isValidLayoutRecord(
        _ layout: WallpaperDisplayLayout,
        maxNameLength: Int,
        seenLayoutIDs: inout Set<String>
    ) -> Bool {
        guard isSafeDisplaySlotID(layout.id),
              seenLayoutIDs.insert(layout.id.lowercased()).inserted,
              isSafeTitle(layout.name, limit: maxNameLength),
              layout.name == layout.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !layout.assignments.isEmpty,
              layout.assignments.count <= 64
        else {
            return false
        }
        return Set(layout.assignments.map(\.displayID)).count == layout.assignments.count
    }

    private func validateParsedLayoutAssignment(_ assignment: WallpaperDisplayAssignment) throws {
        guard Self.isSafeDisplaySlotID(assignment.displayID),
              Self.isSafeTitle(assignment.displayTitle, limit: limits.maximumTitleLength),
              Self.validatedWorkshopID(assignment.wallpaperID) != nil
        else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains an invalid wallpaper or display assignment.")
            )
        }
    }

    /// Scans raw UTF-8 JSON bytes in O(n) time and O(1) stack space to reject excessive nesting
    /// before invoking `JSONSerialization`.
    private func validateJSONDepth(_ data: Data, maximumDepth: Int) throws {
        var scanner = RawPackDepthScanner(maximumDepth: maximumDepth, oversizedError: oversizedElementsError)
        for byte in data {
            try scanner.step(byte)
        }
    }

    static func sanitizationNotes(
        for summary: SetupPackSanitizationSummary,
        context: NoteContext
    ) -> [String] {
        var notes: [String] = []
        if summary.downgradedSpaceWidgets > 0 {
            notes.append(String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac."))
        }
        if summary.omittedImageWidgets > 0 {
            notes.append(String(localized: "Static image sticker widgets were omitted because setup packs do not bundle media files."))
        }
        if summary.strippedPresetPaths > 0 {
            notes.append(String(localized: "Local file paths in property presets were cleared so private paths are not shared."))
        }
        if (summary.strippedUserShortcutBindings ?? 0) > 0 {
            notes.append(String(localized: "Custom app and Apple Shortcut bindings in presets were cleared so they stay local to each Mac."))
        }
        if hasOmittedNonWorkshopContent(summary) {
            notes.append(nonWorkshopOmissionNote(for: context))
        }
        return notes
    }

    private static func hasOmittedNonWorkshopContent(_ summary: SetupPackSanitizationSummary) -> Bool {
        if summary.omittedNonWorkshopPresets > 0 { return true }
        if summary.omittedNonWorkshopLayouts > 0 { return true }
        if summary.omittedNonWorkshopAssignments > 0 { return true }
        return summary.omittedNonWorkshopWidgetScopes > 0
    }

    private static func nonWorkshopOmissionNote(for context: NoteContext) -> String {
        switch context {
        case .export:
            return String(localized: "Local and non-Workshop wallpapers were omitted because setup packs share only Steam Workshop items.")
        case .importPreview:
            return String(localized: "Some local wallpapers from the original Mac were omitted during export.")
        }
    }

    static func allReferencedWorkshopItems(in document: SetupPackDocument) -> [SetupPackWorkshopItem] {
        var collector = PortableWorkshopCollector(mode: .prevalidated)
        for item in document.workshopItems {
            collector.registerItem(item)
        }
        collector.registerAll(document.presets.map(\.preset.wallpaperID))
        collector.registerAll(document.layouts.flatMap(\.assignments).map(\.wallpaperID))
        for widget in document.widgets {
            if case .wallpapers(let ids) = widget.scope {
                collector.registerAll(ids)
            }
        }
        return collector.items
    }

    static func allReferencedDisplays(in document: SetupPackDocument) -> [SetupPackDisplayDescriptor] {
        PortableSetupCodec.referencedDisplays(
            PortableDisplayReferenceQuery(
                base: document.displays,
                layouts: document.layouts,
                widgets: document.widgets,
                treatDisplayOneAsPrimary: false
            )
        )
    }

    private func oversizedElementsError() -> SetupPackFailure {
        SetupPackFailure(
            message: String(localized: "This setup pack exceeds the supported depth or item limits.")
        )
    }
}

private struct RawPackDepthScanner {
    private let maximumDepth: Int
    private let oversizedError: () -> SetupPackFailure
    private var depth = 0
    private var inString = false
    private var escaped = false

    init(maximumDepth: Int, oversizedError: @escaping () -> SetupPackFailure) {
        self.maximumDepth = maximumDepth
        self.oversizedError = oversizedError
    }

    mutating func step(_ byte: UInt8) throws {
        if inString {
            stepString(byte)
            return
        }
        try stepStructural(byte)
    }

    private mutating func stepString(_ byte: UInt8) {
        if escaped {
            escaped = false
        } else if byte == 0x5C {
            escaped = true
        } else if byte == 0x22 {
            inString = false
        }
    }

    private mutating func stepStructural(_ byte: UInt8) throws {
        switch byte {
        case 0x22:
            inString = true
        case 0x7B, 0x5B:
            depth += 1
            if depth > maximumDepth { throw oversizedError() }
        case 0x7D, 0x5D:
            depth -= 1
            if depth < 0 {
                throw SetupPackFailure(message: String(localized: "This file is not a valid WallpaperMachine setup pack."))
            }
        default:
            break
        }
    }
}
