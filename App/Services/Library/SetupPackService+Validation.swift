import Foundation

extension SetupPackService {
    enum NoteContext { case export, importPreview }

    /// Parses and strictly validates raw `.wmpack` bytes. Rejects oversized files, malformed UTF-8,
    /// deeply nested JSON, unknown top-level keys, unsupported schema versions, non-numeric Workshop
    /// IDs, path traversal, binary preset attachments and local image widget references.
    func parseAndValidate(data: Data) throws -> (document: SetupPackDocument, importWarnings: [String]) {
        try validateRawPackBytes(data)
        var document = try decodeSetupPackDocument(from: data)
        try validateDocumentHeader(document)
        try PortableSetupCodec.validateWorkshopItems(
            document.workshopItems,
            maximumCount: limits.maximumWorkshopItems,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedElementsError,
            invalidIDError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid or duplicate Workshop ID.")) },
            invalidTitleError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid wallpaper title.")) }
        )
        try PortableSetupCodec.validateDisplayDescriptors(
            document.displays,
            maximumCount: limits.maximumDisplays,
            maximumTitleLength: limits.maximumTitleLength,
            oversizedError: oversizedElementsError,
            invalidEntryError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid display entry.")) },
            invalidResolutionError: { SetupPackFailure(message: String(localized: "This setup pack contains an invalid display resolution.")) }
        )
        try validateParsedPresets(document.presets)
        let downgradedIncomingSpaceWidgets = try validateParsedWidgets(&document.widgets)
        try validateParsedLayouts(document.layouts)

        var importWarnings: [String] = []
        if downgradedIncomingSpaceWidgets > 0 {
            importWarnings.append(
                String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac.")
            )
        }
        return (document, importWarnings)
    }

    func readRegularFile(at url: URL) throws -> Data {
        try PortableSetupCodec.readRegularFile(
            at: url,
            maximumBytes: limits.maximumFileBytes,
            unsafeFileError: {
                SetupPackFailure(message: String(localized: "Choose a regular .wmpack file, not a symbolic link or folder."))
            },
            invalidSizeError: {
                SetupPackFailure(message: String(localized: "This setup pack is empty or exceeds the 2 MB size limit."))
            }
        )
    }

    private func validateRawPackBytes(_ data: Data) throws {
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
        try validateJSONDepth(data, maximumDepth: limits.maximumJSONDepth)
        let rawJSON: Any
        do {
            rawJSON = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SetupPackFailure(
                message: String(localized: "This file is not a valid WallpaperMachine setup pack.")
            )
        }
        guard let rootObject = rawJSON as? [String: Any] else {
            throw SetupPackFailure(
                message: String(localized: "This file is not a valid WallpaperMachine setup pack.")
            )
        }
        guard Set(rootObject.keys).isSubset(of: Self.allowedTopLevelKeys) else {
            throw SetupPackFailure(
                message: String(localized: "This setup pack contains unsupported fields and was rejected.")
            )
        }
        var visitedNodes = 0
        try PortableSetupCodec.validateJSONTree(
            rootObject,
            maximumDepth: limits.maximumJSONDepth,
            maximumNodes: limits.maximumJSONNodes,
            visited: &visitedNodes,
            oversizedError: oversizedElementsError
        )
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
        if let name = document.name {
            guard Self.isSafeTitle(name, limit: limits.maximumNameLength) else {
                throw SetupPackFailure(message: String(localized: "This setup pack contains an invalid name."))
            }
        }
    }

    private func validateParsedPresets(_ presets: [WallpaperPresetDocument]) throws {
        guard presets.count <= limits.maximumPresets else { throw oversizedElementsError() }
        var seenPresetIDs = Set<String>()
        for presetDoc in presets {
            guard presetDoc.version == WallpaperPresetDocument.currentVersion,
                  presetDoc.assets.isEmpty,
                  Self.validatedWorkshopID(presetDoc.preset.wallpaperID) != nil,
                  seenPresetIDs.insert(presetDoc.preset.id.lowercased()).inserted
            else {
                throw SetupPackFailure(
                    message: String(localized: "This setup pack contains an invalid or non-portable property preset.")
                )
            }
            do {
                try WallpaperPresetStore.validatePortableStructure(presetDoc.preset)
            } catch {
                throw SetupPackFailure(
                    message: String(localized: "This setup pack contains an invalid or non-portable property preset.")
                )
            }
        }
    }

    private func validateParsedWidgets(_ widgets: inout [DesktopWidget]) throws -> Int {
        guard widgets.count <= limits.maximumWidgets else { throw oversizedElementsError() }
        var seenWidgetIDs = Set<String>()
        var downgradedIncomingSpaceWidgets = 0
        for index in widgets.indices {
            var widget = widgets[index]
            guard widget.isValid,
                  seenWidgetIDs.insert(widget.id.lowercased()).inserted,
                  widget.kind != .image,
                  widget.imageAsset == nil
            else {
                throw SetupPackFailure(
                    message: String(localized: "This setup pack contains an invalid or non-portable desktop widget.")
                )
            }
            if case .display(let uuid, let name) = widget.placement {
                guard Self.isSafeDisplaySlotID(uuid),
                      !name.contains("\0"), !name.contains(where: \.isNewline)
                else {
                    throw SetupPackFailure(
                        message: String(localized: "This setup pack contains an invalid display reference in a widget.")
                    )
                }
            }
            switch widget.scope {
            case .everywhere:
                break
            case .wallpapers(let ids):
                guard ids.allSatisfy({ Self.validatedWorkshopID($0) != nil }) else {
                    throw SetupPackFailure(
                        message: String(localized: "This setup pack contains an invalid Workshop ID in a widget scope.")
                    )
                }
            case .spaces:
                widget.scope = .everywhere
                widgets[index] = widget
                downgradedIncomingSpaceWidgets += 1
            }
        }
        return downgradedIncomingSpaceWidgets
    }

    private func validateParsedLayouts(_ layouts: [WallpaperDisplayLayout]) throws {
        guard layouts.count <= limits.maximumLayouts else { throw oversizedElementsError() }
        var seenLayoutIDs = Set<String>()
        for layout in layouts {
            guard Self.isSafeDisplaySlotID(layout.id),
                  seenLayoutIDs.insert(layout.id.lowercased()).inserted,
                  Self.isSafeTitle(layout.name, limit: limits.maximumNameLength),
                  layout.name == layout.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  !layout.assignments.isEmpty,
                  layout.assignments.count <= 64,
                  Set(layout.assignments.map(\.displayID)).count == layout.assignments.count
            else {
                throw SetupPackFailure(
                    message: String(localized: "This setup pack contains an invalid display layout.")
                )
            }
            for assignment in layout.assignments {
                guard Self.isSafeDisplaySlotID(assignment.displayID),
                      Self.isSafeTitle(assignment.displayTitle, limit: limits.maximumTitleLength),
                      Self.validatedWorkshopID(assignment.wallpaperID) != nil
                else {
                    throw SetupPackFailure(
                        message: String(localized: "This setup pack contains an invalid wallpaper or display assignment.")
                    )
                }
            }
        }
    }

    /// Scans raw UTF-8 JSON bytes in O(n) time and O(1) stack space to reject excessive nesting
    /// before invoking `JSONSerialization`.
    private func validateJSONDepth(_ data: Data, maximumDepth: Int) throws {
        var depth = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
            } else {
                switch byte {
                case 0x22:
                    inString = true
                case 0x7B, 0x5B:
                    depth += 1
                    if depth > maximumDepth { throw oversizedElementsError() }
                case 0x7D, 0x5D:
                    depth -= 1
                    if depth < 0 {
                        throw SetupPackFailure(
                            message: String(localized: "This file is not a valid WallpaperMachine setup pack.")
                        )
                    }
                default:
                    break
                }
            }
        }
    }

    static func sanitizationNotes(
        for summary: SetupPackSanitizationSummary,
        context: NoteContext
    ) -> [String] {
        var notes: [String] = []
        if summary.downgradedSpaceWidgets > 0 {
            notes.append(
                String(localized: "Space-pinned widgets were set to show on all Spaces because macOS Space IDs are specific to each Mac.")
            )
        }
        if summary.omittedImageWidgets > 0 {
            notes.append(
                String(localized: "Static image sticker widgets were omitted because setup packs do not bundle media files.")
            )
        }
        if summary.strippedPresetPaths > 0 {
            notes.append(
                String(localized: "Local file paths in property presets were cleared so private paths are not shared.")
            )
        }
        if summary.omittedNonWorkshopPresets > 0 || summary.omittedNonWorkshopLayouts > 0
            || summary.omittedNonWorkshopAssignments > 0 || summary.omittedNonWorkshopWidgetScopes > 0
        {
            switch context {
            case .export:
                notes.append(
                    String(localized: "Local and non-Workshop wallpapers were omitted because setup packs share only Steam Workshop items.")
                )
            case .importPreview:
                notes.append(
                    String(localized: "Some local wallpapers from the original Mac were omitted during export.")
                )
            }
        }
        return notes
    }

    static func allReferencedWorkshopItems(in document: SetupPackDocument) -> [SetupPackWorkshopItem] {
        var byID: [String: SetupPackWorkshopItem] = [:]
        var orderedIDs: [String] = []
        func register(_ id: String, title: String? = nil) {
            if var existing = byID[id] {
                if existing.title == nil, let title { existing.title = title; byID[id] = existing }
            } else {
                byID[id] = SetupPackWorkshopItem(id: id, title: title)
                orderedIDs.append(id)
            }
        }
        for item in document.workshopItems { register(item.id, title: item.title) }
        for preset in document.presets { register(preset.preset.wallpaperID) }
        for layout in document.layouts {
            for assignment in layout.assignments { register(assignment.wallpaperID) }
        }
        for widget in document.widgets {
            if case .wallpapers(let ids) = widget.scope {
                for id in ids { register(id) }
            }
        }
        return orderedIDs.compactMap { byID[$0] }
    }

    static func allReferencedDisplays(in document: SetupPackDocument) -> [SetupPackDisplayDescriptor] {
        PortableSetupCodec.referencedDisplays(
            base: document.displays,
            layouts: document.layouts,
            widgets: document.widgets,
            treatDisplayOneAsPrimary: false
        )
    }

    private func oversizedElementsError() -> SetupPackFailure {
        SetupPackFailure(
            message: String(localized: "This setup pack exceeds the supported depth or item limits.")
        )
    }
}
