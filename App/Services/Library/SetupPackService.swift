import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Exports, validates, previews and remaps lightweight shareable `.wmpack` setup packs.
///
/// A `.wmpack` file is a compact, strictly validated UTF-8 JSON document containing referenced
/// Steam Workshop IDs, sanitized property presets, portable desktop widget configurations and
/// display layouts. It never contains media binaries, Steam credentials/sessions, machine-local
/// Space UUIDs or private local filesystem paths.
struct SetupPackService: Sendable {
    static let fileExtension = "wmpack"
    static let contentType = UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json

    let supportRoot: URL
    let storageRoot: URL
    let limits: SetupPackLimits

    static let allowedTopLevelKeys: Set<String> = [
        "format", "version", "createdAt", "name", "displays",
        "workshopItems", "presets", "widgets", "layouts", "sanitization",
    ]

    init(
        supportRoot: URL = ClientPaths.supportURL,
        storageRoot: URL? = nil,
        limits: SetupPackLimits = .init()
    ) {
        self.supportRoot = supportRoot.standardizedFileURL.resolvingSymlinksInPath()
        self.storageRoot = (storageRoot ?? supportRoot).standardizedFileURL.resolvingSymlinksInPath()
        self.limits = limits
    }

    // MARK: - Strict Workshop ID & identifier validation

    /// Returns the canonical ASCII decimal Workshop ID, or nil if `raw` is not a strict positive
    /// integer without leading zeros, signs, whitespace, path separators or traversal characters.
    static func validatedWorkshopID(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= 20,
              raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let parsed = UInt64(raw), parsed > 0,
              String(parsed) == raw
        else { return nil }
        return raw
    }

    static func isSafeDisplaySlotID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.utf8.count <= 128 && raw != "." && raw != ".."
            && !raw.contains("/") && !raw.contains("\\") && !raw.contains("\0")
            && !raw.contains(where: \.isNewline)
    }

    static func isSafeTitle(_ raw: String, limit: Int) -> Bool {
        !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && raw.count <= limit
            && !raw.contains("\0")
            && !raw.contains(where: \.isNewline)
    }

    // MARK: - Export

    /// Builds a sanitized `SetupPackDocument` and returns its encoded UTF-8 JSON bytes and report.
    func buildDocument(from input: SetupPackExportInput) throws -> (document: SetupPackDocument, data: Data, report: SetupPackExportReport) {
        var sanitization = SetupPackSanitizationSummary()
        var workshopIDs = Set(input.activeWallpaperIDs.compactMap(input.workshopID))
        var slots = PortableDisplaySlotAllocator(
            targets: input.displays,
            maximumTitleLength: limits.maximumTitleLength
        )

        let sanitizedPresets = try sanitizeExportPresets(
            input.presets, verifiedID: input.workshopID, sanitization: &sanitization, workshopIDs: &workshopIDs
        )
        var sanitizedWidgets = sanitizeExportWidgets(
            input.widgets, verifiedID: input.workshopID, slots: &slots, sanitization: &sanitization, workshopIDs: &workshopIDs
        )
        var sanitizedLayouts = sanitizeExportLayouts(
            input.layouts, verifiedID: input.workshopID, slots: &slots, sanitization: &sanitization, workshopIDs: &workshopIDs
        )
        let descriptors = slots.canonicalizePrimaryFirst(
            widgets: &sanitizedWidgets, layouts: &sanitizedLayouts
        )
        let validName = try validatedExportName(input.name)
        let workshopItems = buildExportWorkshopItems(
            from: workshopIDs, libraryTitles: input.libraryTitles
        )

        let document = SetupPackDocument(
            createdAt: input.createdAt,
            name: validName,
            displays: descriptors,
            workshopItems: workshopItems,
            presets: sanitizedPresets,
            widgets: sanitizedWidgets,
            layouts: sanitizedLayouts,
            sanitization: sanitization.hasAdjustments ? sanitization : nil
        )
        try ensureDocumentHasShareableContent(document)

        let data = try PortableSetupCodec.makeEncoder().encode(document)
        _ = try parseAndValidate(data: data)

        let report = SetupPackExportReport(
            destination: nil,
            byteCount: data.count,
            workshopItemCount: document.workshopItems.count,
            presetCount: document.presets.count,
            widgetCount: document.widgets.count,
            layoutCount: document.layouts.count,
            sanitization: sanitization,
            notes: Self.sanitizationNotes(for: sanitization, context: .export)
        )
        return (document, data, report)
    }

    private func sanitizeExportPresets(
        _ presets: [WallpaperPropertyPreset],
        verifiedID: (String) -> String?,
        sanitization: inout SetupPackSanitizationSummary,
        workshopIDs: inout Set<String>
    ) throws -> [WallpaperPresetDocument] {
        var sanitized: [WallpaperPresetDocument] = []
        for preset in presets {
            guard let validWorkshopID = verifiedID(preset.wallpaperID) else {
                sanitization.omittedNonWorkshopPresets += 1
                continue
            }
            var copy = preset
            copy.wallpaperID = validWorkshopID
            for index in copy.properties.indices {
                var property = copy.properties[index]
                let outcome = PortableSetupCodec.sanitizePresetProperty(
                    &property, policy: .setupPack
                )
                if outcome.strippedPath { sanitization.strippedPresetPaths += 1 }
                if outcome.strippedShortcut {
                    sanitization.strippedUserShortcutBindings = (sanitization.strippedUserShortcutBindings ?? 0) + 1
                }
                copy.properties[index] = property
            }
            try WallpaperPresetStore.validatePortableStructure(copy)
            workshopIDs.insert(validWorkshopID)
            sanitized.append(WallpaperPresetDocument(preset: copy, assets: [:]))
        }
        return sanitized
    }

    private func sanitizeExportWidgets(
        _ widgets: [DesktopWidget],
        verifiedID: (String) -> String?,
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SetupPackSanitizationSummary,
        workshopIDs: inout Set<String>
    ) -> [DesktopWidget] {
        var sanitized: [DesktopWidget] = []
        for widget in widgets {
            if widget.kind == .image || widget.imageAsset != nil {
                sanitization.omittedImageWidgets += 1
                continue
            }
            var copy = widget.clamped()
            copy.imageAsset = nil
            switch copy.scope {
            case .everywhere:
                break
            case .spaces:
                copy.scope = .everywhere
                sanitization.downgradedSpaceWidgets += 1
            case .wallpapers(let ids):
                let portableIDs = ids.compactMap(verifiedID)
                if portableIDs.count != ids.count {
                    sanitization.omittedNonWorkshopWidgetScopes += (ids.count - portableIDs.count)
                }
                // A widget scoped only to local projects should not appear everywhere.
                guard !portableIDs.isEmpty else { continue }
                copy.scope = .wallpapers(portableIDs)
                workshopIDs.formUnion(portableIDs)
            }
            if case .display(let uuid, let name) = copy.placement {
                let slot = slots.register(sourceKey: uuid, fallbackName: name)
                copy.placement = .display(uuid: slot.slotID, name: slot.name)
            }
            sanitized.append(copy)
        }
        return sanitized
    }

    private func sanitizeExportLayouts(
        _ layouts: [WallpaperDisplayLayout],
        verifiedID: (String) -> String?,
        slots: inout PortableDisplaySlotAllocator,
        sanitization: inout SetupPackSanitizationSummary,
        workshopIDs: inout Set<String>
    ) -> [WallpaperDisplayLayout] {
        var sanitized: [WallpaperDisplayLayout] = []
        for layout in layouts {
            var portableAssignments: [WallpaperDisplayAssignment] = []
            var seenSlots = Set<String>()
            for assignment in layout.assignments {
                guard let validWorkshopID = verifiedID(assignment.wallpaperID) else {
                    sanitization.omittedNonWorkshopAssignments += 1
                    continue
                }
                let slot = slots.register(
                    sourceKey: assignment.displayID, fallbackName: assignment.displayTitle
                )
                guard seenSlots.insert(slot.slotID).inserted else { continue }
                workshopIDs.insert(validWorkshopID)
                portableAssignments.append(
                    WallpaperDisplayAssignment(
                        displayID: slot.slotID,
                        displayTitle: slot.name,
                        wallpaperID: validWorkshopID
                    )
                )
            }
            if portableAssignments.isEmpty {
                sanitization.omittedNonWorkshopLayouts += 1
                continue
            }
            sanitized.append(
                WallpaperDisplayLayout(
                    id: layout.id,
                    name: layout.name,
                    assignments: portableAssignments,
                    autoApplyOnConnect: layout.autoApplyOnConnect
                )
            )
        }
        return sanitized
    }

    private func validatedExportName(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard Self.isSafeTitle(trimmed, limit: limits.maximumNameLength) else {
            throw SetupPackFailure(message: String(localized: "Enter a setup pack name of 1–128 characters."))
        }
        return trimmed
    }

    private func buildExportWorkshopItems(
        from workshopIDs: Set<String>,
        libraryTitles: [String: String]
    ) -> [SetupPackWorkshopItem] {
        workshopIDs.sorted().map { id in
            let title = libraryTitles[id].flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\0", with: "")
                guard !trimmed.isEmpty else { return nil }
                return String(trimmed.prefix(limits.maximumTitleLength))
            }
            return SetupPackWorkshopItem(id: id, title: title)
        }
    }

    private func ensureDocumentHasShareableContent(_ document: SetupPackDocument) throws {
        guard !document.workshopItems.isEmpty || !document.presets.isEmpty
            || !document.widgets.isEmpty || !document.layouts.isEmpty
        else {
            throw SetupPackFailure(
                message: String(localized: "Nothing shareable was selected. Choose at least one Workshop wallpaper, preset, layout or portable widget.")
            )
        }
    }

    /// Exports a sanitized `.wmpack` file atomically to `destination`, refusing locations inside
    /// WallpaperMachine's support or library storage folders.
    @discardableResult
    func export(to destination: URL, input: SetupPackExportInput) throws -> SetupPackExportReport {
        try Task.checkCancellation()
        let standardized = destination.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(destination.lastPathComponent)
        guard standardized.pathExtension.lowercased() == Self.fileExtension,
              !PortableSetupCodec.contains(standardized, in: supportRoot),
              !PortableSetupCodec.contains(standardized, in: storageRoot)
        else {
            throw SetupPackFailure(
                message: String(localized: "Save the setup pack outside WallpaperMachine’s support folder with the .wmpack extension.")
            )
        }
        let built = try buildDocument(from: input)
        try Task.checkCancellation()
        try built.data.write(to: standardized, options: .atomic)
        var report = built.report
        report.destination = standardized
        return report
    }

    // MARK: - Strict Read, Validation & Preview

    /// Safely reads a regular `.wmpack` file without following symlinks and enforces size, UTF-8,
    /// JSON depth/node count and schema limits before returning a preview.
    func preview(
        fileAt url: URL,
        installedWallpaperIDs: Set<String>,
        verifiedWorkshopIDs: Set<String> = [],
        connectedDisplays: [SetupPackTargetDisplay]
    ) throws -> SetupPackPreview {
        let data = try readRegularFile(at: url)
        return try preview(
            data: data,
            fileName: url.lastPathComponent,
            installedWallpaperIDs: installedWallpaperIDs,
            verifiedWorkshopIDs: verifiedWorkshopIDs,
            connectedDisplays: connectedDisplays
        )
    }

    func preview(
        data: Data,
        fileName: String,
        installedWallpaperIDs: Set<String>,
        verifiedWorkshopIDs: Set<String> = [],
        connectedDisplays: [SetupPackTargetDisplay]
    ) throws -> SetupPackPreview {
        let validated = try validatedContents(data: data)
        let inventory = PortableWorkshopInventory(
            validated.workshopItems, occupied: installedWallpaperIDs, verified: verifiedWorkshopIDs
        )
        let document = validated.document.excludingProjects(Set(inventory.conflicts.map(\.id)))
        let sourceDisplays = validated.displays
        let suggested = Self.suggestDisplayMapping(
            sourceDisplays: sourceDisplays,
            targetDisplays: connectedDisplays
        )
        var notes = validated.importWarnings
        if !inventory.conflicts.isEmpty { notes.append(PortableWorkshopInventory.conflictNote) }
        if let sanitization = document.sanitization {
            notes.append(contentsOf: Self.sanitizationNotes(for: sanitization, context: .importPreview))
        }
        return SetupPackPreview(
            fileName: fileName,
            document: document,
            byteCount: data.count,
            digest: WallpaperBackupFiles.digest(data),
            installedWorkshopItems: inventory.installed,
            missingWorkshopItems: inventory.missing,
            conflictingWorkshopItems: inventory.conflicts,
            sourceDisplays: sourceDisplays,
            suggestedDisplayMapping: suggested,
            notes: notes
        )
    }

    // MARK: - Automatic Display Remapping & Import Plan

    /// Computes a best-fit automatic mapping from exported source displays to the connected
    /// displays on this Mac: primary-to-primary first, then normalized name match, then resolution /
    /// aspect ratio match, then remaining unused displays, falling back to primary when the pack
    /// has more displays than this Mac.
    static func suggestDisplayMapping(
        sourceDisplays: [SetupPackDisplayDescriptor],
        targetDisplays: [SetupPackTargetDisplay]
    ) -> [String: String] {
        guard !sourceDisplays.isEmpty, !targetDisplays.isEmpty else { return [:] }
        var mapping: [String: String] = [:]
        var usedTargets = Set<String>()

        func normalizedName(_ raw: String) -> String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasSuffix(")"), let open = s.lastIndex(of: "("), open > s.startIndex {
                s = String(s[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return s.lowercased()
        }

        if let primarySource = sourceDisplays.first(where: \.isPrimary),
           let primaryTarget = targetDisplays.first(where: \.isPrimary)
        {
            mapping[primarySource.id] = primaryTarget.displayID
            usedTargets.insert(primaryTarget.displayID)
        }
        for source in sourceDisplays where mapping[source.id] == nil {
            let wanted = normalizedName(source.name)
            if let match = targetDisplays.first(where: {
                !usedTargets.contains($0.displayID) && normalizedName($0.title) == wanted
            }) {
                mapping[source.id] = match.displayID
                usedTargets.insert(match.displayID)
            }
        }
        for source in sourceDisplays where mapping[source.id] == nil {
            if let w = source.width, let h = source.height,
               let match = targetDisplays.first(where: {
                   !usedTargets.contains($0.displayID) && $0.width == w && $0.height == h
               })
            {
                mapping[source.id] = match.displayID
                usedTargets.insert(match.displayID)
            }
        }
        let fallbackTarget = targetDisplays.first(where: \.isPrimary) ?? targetDisplays[0]
        for source in sourceDisplays where mapping[source.id] == nil {
            if let unused = targetDisplays.first(where: { !usedTargets.contains($0.displayID) }) {
                mapping[source.id] = unused.displayID
                usedTargets.insert(unused.displayID)
            } else {
                mapping[source.id] = fallbackTarget.displayID
            }
        }
        return mapping
    }

    /// Builds the remapped, ready-to-apply payload for `preview` using the user's `options`.
    /// Never includes missing Workshop downloads unless `options.queueMissingDownloadsConfirmed` is true.
    func prepareImportPlan(
        preview: SetupPackPreview,
        options: SetupPackImportOptions,
        connectedDisplays: [SetupPackTargetDisplay],
        localProjectIDs: Set<String> = []
    ) throws -> SetupPackImportPlan {
        let mapping = PortableDisplayMapping(
            sources: preview.sourceDisplays, targets: connectedDisplays,
            suggested: preview.suggestedDisplayMapping, chosen: options.displayMapping
        )

        // A local import can claim an ID while the review sheet is open.
        let document = preview.document.excludingProjects(localProjectIDs)
        var notes: [String] = []
        if !preview.conflictingWorkshopItems.isEmpty || document != preview.document {
            notes.append(PortableWorkshopInventory.conflictNote)
        }
        let presets = options.includePresets ? document.presets.map(\.preset) : []
        let widgets = options.includeWidgets
            ? remapImportWidgets(document.widgets, mapping: mapping, notes: &notes)
            : []
        let layouts = options.includeLayouts
            ? remapImportLayouts(document.layouts, mapping: mapping, notes: &notes)
            : []
        let confirmedDownloads = options.queueMissingDownloadsConfirmed
            ? preview.missingWorkshopItems
            : []

        return SetupPackImportPlan(
            presets: presets,
            widgets: widgets,
            layouts: layouts,
            confirmedDownloadWorkshopIDs: confirmedDownloads,
            notes: notes
        )
    }

    private func remapImportWidgets(
        _ rawWidgets: [DesktopWidget],
        mapping: PortableDisplayMapping,
        notes: inout [String]
    ) -> [DesktopWidget] {
        var widgets: [DesktopWidget] = []
        var skippedWidgets = 0
        for raw in rawWidgets {
            if let remapped = PortableSetupCodec.remapImportedWidget(raw, mapping: mapping) {
                widgets.append(remapped)
            } else {
                skippedWidgets += 1
            }
        }
        if skippedWidgets > 0 {
            notes.append(
                String(localized: "Skipped \(skippedWidgets) widget(s) pinned to unmapped displays.")
            )
        }
        return widgets
    }

    private func remapImportLayouts(
        _ rawLayouts: [WallpaperDisplayLayout],
        mapping: PortableDisplayMapping,
        notes: inout [String]
    ) -> [WallpaperDisplayLayout] {
        var layouts: [WallpaperDisplayLayout] = []
        var skippedLayouts = 0
        for raw in rawLayouts {
            let remapped = PortableSetupCodec.remapLayoutAssignments(
                raw.assignments, mapping: mapping
            )
            guard !remapped.isEmpty else {
                skippedLayouts += 1
                continue
            }
            layouts.append(
                WallpaperDisplayLayout(
                    id: UUID().uuidString,
                    name: raw.name,
                    assignments: remapped,
                    autoApplyOnConnect: raw.autoApplyOnConnect
                )
            )
        }
        if skippedLayouts > 0 {
            notes.append(
                String(localized: "Skipped \(skippedLayouts) display layout(s) with no mapped target displays.")
            )
        }
        return layouts
    }
}

private extension SetupPackDocument {
    func excludingProjects(_ ids: Set<String>) -> Self {
        guard !ids.isEmpty else { return self }
        let conflicts = PortableWallpaperConflicts(ids: ids)
        var filtered = self
        filtered.presets.removeAll { ids.contains($0.preset.wallpaperID) }
        filtered.widgets = widgets.compactMap(conflicts.widget)
        filtered.layouts = layouts.compactMap(conflicts.layout)
        return filtered
    }
}
