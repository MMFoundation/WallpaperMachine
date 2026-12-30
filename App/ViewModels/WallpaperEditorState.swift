import Foundation
import Observation

/// An inspector row belongs to the screen that drew it. Its role (especially
/// "primary") can be inherited by a different screen while a command waits.
struct WallpaperDisplayTarget: Hashable, Sendable {
    let id: String
    let physicalID: UInt32?
}

@MainActor
@Observable
final class WallpaperEditorState {
    struct FieldKey: Hashable {
        let wallpaperID: String
        let fieldID: String
    }

    struct ScalingDraft: Equatable {
        let text: String
        let value: Double?
        let errorMessage: String?
        let target: WallpaperDisplayTarget
    }

    /// The exact local fields an Apply or Revert acts on. The bridge can suspend while the
    /// user finishes another keystroke, including a change in a previously empty field.
    struct SubmittedFields {
        let wallpaperID: String
        let scaling: [FieldKey: ScalingDraft]
        let text: [FieldKey: String]
    }

    @ObservationIgnored var physicalDisplayID: (@MainActor (String) -> UInt32?)?
    let inspectorDrags = InspectorDraftSaves()
    /// The exact committed options, also when Apply came from the preview or a tile.
    @ObservationIgnored var onWallpaperOptionsApplied: (@MainActor (BridgeWallpaperOptionsSnapshot) -> Void)?
    /// Enabled and scale edits that have reached the bridge still wait for Apply.
    /// Keep their original identities even while a refresh omits a disconnected row.
    private(set) var stagedDisplays: [FieldKey: WallpaperDisplayTarget] = [:]
    private(set) var scalingDrafts: [FieldKey: ScalingDraft] = [:]
    private(set) var propertyTextDrafts: [FieldKey: String] = [:]
    /// The value a slider or colour is being dragged to. Shown on the previews, never kept as an
    /// edit, so it is not a draft: it does not make the wallpaper dirty or block a preset, and the
    /// edit that ends the drag, a revert, an apply or a switch to another wallpaper drops it.
    @ObservationIgnored private(set) var propertyPreviewValues: [FieldKey: BridgePropertyValue] = [:]
    /// A Wallpaper Engine option of one wallpaper.
    struct EngineFieldKey: Hashable {
        let wallpaperID: String
        let option: BridgeEngineOptionId
    }
    /// The value a Wallpaper Engine option's slider is being dragged to, held like
    /// `propertyPreviewValues`: shown, never an edit.
    @ObservationIgnored private(set) var engineOptionPreviewValues: [EngineFieldKey: BridgePropertyValue] = [:]
    var expandedSections: [FieldKey: Bool] = [:]

    static func scalingFormat(locale: Locale = .current) -> FloatingPointFormatStyle<Double> {
        .number.locale(locale).grouping(.never).precision(.fractionLength(0...8))
    }

    func setScalingText(_ text: String, key: FieldKey, locale: Locale = .current,
                        target: WallpaperDisplayTarget? = nil) {
        let original = scalingDrafts[key]?.target ?? stagedDisplays[key] ?? target
            ?? WallpaperDisplayTarget(id: key.fieldID, physicalID: physicalDisplayID?(key.fieldID))
        if let target, target != original { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation's parse strategy accepts numeric prefixes (for example "1abc").
        // Check the complete decimal token before using the matching locale parser.
        let decimal = locale.decimalSeparator?.first ?? "."
        var sawDecimal = false
        var sawDigit = false
        var validToken = true
        for (index, character) in trimmed.enumerated() {
            if index == 0 && (character == "+" || character == "-") { continue }
            if character == decimal && !sawDecimal {
                sawDecimal = true
            } else if character.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) {
                sawDigit = true
            } else {
                validToken = false
                break
            }
        }
        let strategy = FloatingPointParseStrategy(format: Self.scalingFormat(locale: locale), lenient: false)
        let value = try? strategy.parse(trimmed)
        if let value, value.isFinite, value > 0, validToken, sawDigit {
            scalingDrafts[key] = ScalingDraft(text: text, value: value, errorMessage: nil, target: original)
        } else {
            scalingDrafts[key] = ScalingDraft(text: text, value: nil,
                errorMessage: String(localized: "Enter a finite scaling factor greater than zero."), target: original)
        }
    }

    func rememberDisplayEdit(_ target: WallpaperDisplayTarget, in options: BridgeWallpaperOptionsSnapshot) {
        let key = FieldKey(wallpaperID: options.wallpaperId, fieldID: target.id)
        let row = options.displayConfigurations.first { $0.displayId == target.id }
        if row?.staged ?? options.dirty {
            // A second edit or a new snapshot cannot retarget the first one.
            if stagedDisplays[key] == nil { stagedDisplays[key] = target }
        } else if row != nil, stagedDisplays[key] == target {
            stagedDisplays[key] = nil
        }
    }

    func hasConflictingDisplayEdit(_ target: WallpaperDisplayTarget, wallpaperID: String) -> Bool {
        let key = FieldKey(wallpaperID: wallpaperID, fieldID: target.id)
        if let original = stagedDisplays[key], original != target { return true }
        if let draft = scalingDrafts[key], draft.target != target { return true }
        return false
    }

    func setPropertyText(_ text: String, key: FieldKey) { propertyTextDrafts[key] = text }
    func clearScaling(_ key: FieldKey) { scalingDrafts.removeValue(forKey: key) }
    func clearPropertyText(_ key: FieldKey) { propertyTextDrafts.removeValue(forKey: key) }

    func setPropertyPreview(_ value: BridgePropertyValue, key: FieldKey) { propertyPreviewValues[key] = value }

    /// Drops the value being dragged for one property. Returns whether there was one.
    @discardableResult
    func clearPropertyPreview(_ key: FieldKey) -> Bool { propertyPreviewValues.removeValue(forKey: key) != nil }

    /// Drops every value being dragged for a wallpaper, its Wallpaper Engine options' included.
    /// Returns whether there was one.
    @discardableResult
    func clearPropertyPreviews(wallpaperID: String) -> Bool {
        let before = propertyPreviewValues.count + engineOptionPreviewValues.count
        propertyPreviewValues = propertyPreviewValues.filter { $0.key.wallpaperID != wallpaperID }
        engineOptionPreviewValues = engineOptionPreviewValues.filter { $0.key.wallpaperID != wallpaperID }
        return propertyPreviewValues.count + engineOptionPreviewValues.count != before
    }

    /// Drops the values being dragged for every wallpaper but one. Returns the wallpapers that had some.
    func clearPropertyPreviews(except wallpaperID: String) -> Set<String> {
        let others = Set(propertyPreviewValues.keys.map(\.wallpaperID))
            .union(engineOptionPreviewValues.keys.map(\.wallpaperID)).subtracting([wallpaperID])
        propertyPreviewValues = propertyPreviewValues.filter { $0.key.wallpaperID == wallpaperID }
        engineOptionPreviewValues = engineOptionPreviewValues.filter { $0.key.wallpaperID == wallpaperID }
        return others
    }

    func setEngineOptionPreview(_ value: BridgePropertyValue, key: EngineFieldKey) {
        engineOptionPreviewValues[key] = value
    }

    /// Drops the value being dragged for one Wallpaper Engine option. Returns whether there was one.
    @discardableResult
    func clearEngineOptionPreview(_ key: EngineFieldKey) -> Bool {
        engineOptionPreviewValues.removeValue(forKey: key) != nil
    }

    /// Drops the values being dragged for every Wallpaper Engine option of a wallpaper. Returns
    /// whether there was one.
    @discardableResult
    func clearEngineOptionPreviews(wallpaperID: String) -> Bool {
        let before = engineOptionPreviewValues.count
        engineOptionPreviewValues = engineOptionPreviewValues.filter { $0.key.wallpaperID != wallpaperID }
        return engineOptionPreviewValues.count != before
    }

    /// The Wallpaper Engine option values the bridge is told to show on top of the draft, in a
    /// fixed order.
    func engineOptionPreviews(wallpaperID: String) -> [BridgeEngineOptionEdit] {
        engineOptionPreviewValues.filter { $0.key.wallpaperID == wallpaperID }
            .sorted { "\($0.key.option)" < "\($1.key.option)" }
            .map { BridgeEngineOptionEdit(option: $0.key.option, value: $0.value) }
    }

    /// What the bridge is told to show on top of the wallpaper's draft, in a fixed order.
    func propertyPreviews(wallpaperID: String) -> [BridgePropertyEdit] {
        propertyPreviewValues.filter { $0.key.wallpaperID == wallpaperID }
            .sorted { $0.key.fieldID < $1.key.fieldID }
            .map { BridgePropertyEdit(propertyId: $0.key.fieldID, value: $0.value) }
    }

    func hasPendingEdits(wallpaperID: String) -> Bool {
        scalingDrafts.keys.contains { $0.wallpaperID == wallpaperID }
            || stagedDisplays.keys.contains { $0.wallpaperID == wallpaperID }
            || propertyTextDrafts.keys.contains { $0.wallpaperID == wallpaperID }
    }

    func hasInvalidScaling(wallpaperID: String) -> Bool {
        scalingDrafts.contains { $0.key.wallpaperID == wallpaperID && $0.value.value == nil }
    }

    func submittedFields(wallpaperID: String) -> SubmittedFields {
        SubmittedFields(
            wallpaperID: wallpaperID,
            scaling: scalingDrafts.filter { $0.key.wallpaperID == wallpaperID },
            text: propertyTextDrafts.filter { $0.key.wallpaperID == wallpaperID })
    }

    func finish(_ submitted: SubmittedFields) {
        let id = submitted.wallpaperID
        stagedDisplays = stagedDisplays.filter { $0.key.wallpaperID != id }
        for (key, draft) in submitted.scaling where scalingDrafts[key] == draft {
            clearScaling(key)
        }
        for (key, text) in submitted.text where propertyTextDrafts[key] == text {
            clearPropertyText(key)
        }
        clearPropertyPreviews(wallpaperID: id)
    }

    func discard(wallpaperID: String) {
        stagedDisplays = stagedDisplays.filter { $0.key.wallpaperID != wallpaperID }
        scalingDrafts = scalingDrafts.filter { $0.key.wallpaperID != wallpaperID }
        propertyTextDrafts = propertyTextDrafts.filter { $0.key.wallpaperID != wallpaperID }
        clearPropertyPreviews(wallpaperID: wallpaperID)
    }
    func reconcile(wallpaperID: String, displayIDs: Set<String>? = nil, textPropertyIDs: Set<String>) {
        if let displayIDs {
            scalingDrafts = scalingDrafts.filter { $0.key.wallpaperID != wallpaperID || displayIDs.contains($0.key.fieldID) }
        }
        propertyTextDrafts = propertyTextDrafts.filter { $0.key.wallpaperID != wallpaperID || textPropertyIDs.contains($0.key.fieldID) }
    }
}

extension BridgeStore {
    /// A colour edit still settling can delay an explicit activation before it
    /// reaches the queue. A newer choice for that same screen wins during this gap.
    func finishInspectorDragsBeforeActivation(_ id: String, displays: [String]? = nil) async throws {
        guard let pending = editorState.inspectorDrags.finish(id) else { return }
        func targets() -> Set<WallpaperDisplayTarget> {
            let ids = displays ?? WallpaperDisplayTransfer.Request.everywhere(wallpaperID: id)
                .displayIDs(in: displayTransferSnapshot())
            return Set(ids.map(wallpaperDisplayTarget))
        }
        let expected = targets()
        let slots = expected.map { Self.activationSlot(displayId: $0.id) }
        commands.noteUserChoice(in: slots)
        let revisions = slots.map { commands.userRevision(for: $0) }
        try await pending.value
        try Task.checkCancellation()
        guard slots.map({ commands.userRevision(for: $0) }) == revisions else { throw CancellationError() }
        guard targets() == expected else { throw WallpaperDisplayLayoutError.changed }
    }

    func wallpaperDisplayTarget(_ displayID: String) -> WallpaperDisplayTarget {
        WallpaperDisplayTarget(id: displayID, physicalID: physicalDisplayID(displayID))
    }

    /// A playback change alone is fine: a wallpaper can be edited while another plays.
    /// A disconnected, mirrored or reassigned physical screen cannot receive this edit.
    func validateWallpaperDisplay(_ target: WallpaperDisplayTarget, wallpaperID: String,
                                  options: BridgeWallpaperOptionsSnapshot? = nil) throws {
        try validateActivationTarget(target.id, expectedPhysicalID: target.physicalID)
        if editorState.hasConflictingDisplayEdit(target, wallpaperID: wallpaperID) {
            throw WallpaperDisplayLayoutError.changed
        }
        if let options {
            guard let row = options.displayConfigurations.first(where: { $0.displayId == target.id }) else {
                throw WallpaperDisplayLayoutError.changed
            }
            if let physical = ResolvedDisplayTitles.liveDisplayID(row.displayId, title: row.title),
               physical != target.physicalID {
                throw WallpaperDisplayLayoutError.changed
            }
        }
    }

    /// Only validate edited screens. A disconnected toolbar target must not prevent
    /// saving an unrelated text property or an edit on a different display.
    func validateWallpaperDisplayDrafts(_ id: String, options: BridgeWallpaperOptionsSnapshot? = nil) throws {
        if let options, options.wallpaperId == id {
            for row in options.displayConfigurations where row.staged {
                let target = wallpaperDisplayTarget(row.displayId)
                try validateWallpaperDisplay(target, wallpaperID: id, options: options)
                editorState.rememberDisplayEdit(target, in: options)
            }
        }
        for (key, target) in editorState.stagedDisplays where key.wallpaperID == id {
            try validateWallpaperDisplay(target, wallpaperID: id, options: options)
        }
        for (key, draft) in editorState.scalingDrafts where key.wallpaperID == id {
            try validateWallpaperDisplay(draft.target, wallpaperID: id, options: options)
        }
    }
}
