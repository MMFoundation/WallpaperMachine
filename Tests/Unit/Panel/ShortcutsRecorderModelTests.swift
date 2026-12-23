import AppKit
import Carbon
import XCTest

@testable import WallpaperMachine

/// Recording a shortcut on Settings › Keyboard shortcuts: which presses end the recording, which one
/// is recorded and what a refusal does. The monitors that listen to the keyboard are not installed;
/// the tests feed the presses.
@MainActor
final class ShortcutsRecorderModelTests: SettingsBTestCase {
  private let allThree: NSEvent.ModifierFlags = [.command, .option, .control]

  private func recorder(_ panel: PanelFixture) -> ShortcutsRecorderModel {
    ShortcutsRecorderModel(controller: panel.controller, installsMonitors: false)
  }

  private func slot(_ action: HotKeyAction, _ index: Int = 0) -> ShortcutsRecorderModel.Slot {
    .init(owner: .action(action), index: index)
  }

  func testAddingChangingAndClearingASecondShortcutPreservesTheFirst() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let model = recorder(panel)
      try await controller.setHotKey(.nextWallpaper, keyCode: UInt16(kVK_ANSI_N), modifierFlags: allThree)
      let second = slot(.nextWallpaper, 1)
      model.begin(second)
      model.cancel()
      XCTAssertEqual(model.focus, second)
      XCTAssertEqual(controller.hotKeys.bindings[.nextWallpaper]?.count, 1)
      model.begin(second)
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_RightArrow), modifierFlags: .option))
      @MainActor func shortcuts() -> [String]? {
        controller.hotKeyRows.first { $0.action == .nextWallpaper }?.shortcuts
      }
      try await panel.waitUntil { shortcuts() == ["⌃⌥⌘N", "⌥→"] }
      let entries = GlobalHotKeys.registrations(for: controller.hotKeys)
      XCTAssertEqual(entries.map(\.owner), [.action(.nextWallpaper), .action(.nextWallpaper)])
      let arrow = try XCTUnwrap(entries.last)
      XCTAssertNotEqual(arrow.id, HotKeyAction.nextWallpaper.identifier)
      model.begin(second)
      XCTAssertTrue(model.handleRegisteredPress(id: arrow.id))
      try await panel.waitUntil { !controller.isBusy(second.owner.setKey) }
      XCTAssertNil(controller.errors.actionError, "the recorder saw the second key, not the first")
      model.begin(slot(.nextWallpaper))
      XCTAssertTrue(model.handleRegisteredPress(id: arrow.id))
      try await panel.waitUntil { controller.errors.actionError != nil }
      XCTAssertEqual(shortcuts(), ["⌃⌥⌘N", "⌥→"])
      controller.errors.clearAction()
      model.begin(second)
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_F13), modifierFlags: []))
      try await panel.waitUntil { shortcuts() == ["⌃⌥⌘N", "F13"] }
      try await controller.clearHotKey(.nextWallpaper, at: 1)
      XCTAssertEqual(shortcuts(), ["⌃⌥⌘N"])
    }
  }

  func testOnlyTheRowThatIsRecordingTakesAPressAndTheFirstKeyEndsIt() async throws {
    try await withPanel { panel in
      let model = recorder(panel)
      XCTAssertFalse(model.handle(keyCode: UInt16(kVK_ANSI_P), modifierFlags: allThree), "nothing records")
      model.begin(slot(.togglePlayback))
      XCTAssertEqual(model.recording, slot(.togglePlayback))
      XCTAssertEqual(model.focus, slot(.togglePlayback), "focus goes to the row's first button")
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_ANSI_P), modifierFlags: allThree))
      XCTAssertNil(model.recording, "a press ends the recording")
      try await panel.waitUntil { panel.controller.hotKeys.bindings[.togglePlayback] != nil }
      XCTAssertEqual(panel.controller.hotKeyRows.first { $0.action == .togglePlayback }?.shortcuts.first, "⌃⌥⌘P")
      XCTAssertFalse(model.handle(keyCode: UInt16(kVK_ANSI_Q), modifierFlags: allThree), "and the next press is nobody's")
    }
  }

  func testABareModifierKeepsWaitingAndIsLeftForTheSystem() async throws {
    try await withPanel { panel in
      let model = recorder(panel)
      model.begin(slot(.nextWallpaper))
      for key in [kVK_Command, kVK_Shift, kVK_Option, kVK_Control, kVK_CapsLock, kVK_Function, kVK_RightCommand] {
        XCTAssertFalse(model.handle(keyCode: UInt16(key), modifierFlags: allThree), "\(key)")
        XCTAssertEqual(model.recording, slot(.nextWallpaper), "still waiting for the key itself")
      }
    }
  }

  func testEscapeCancelsUnlessACommandOptionOrControlMakesItACombination() async throws {
    try await withPanel { panel in
      let model = recorder(panel)
      model.begin(slot(.nextWallpaper))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_Escape), modifierFlags: []))
      XCTAssertNil(model.recording)
      XCTAssertEqual(model.focus, slot(.nextWallpaper), "focus returns to the row's button")
      model.begin(slot(.nextWallpaper))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_Escape), modifierFlags: [.shift]), "Shift is no modifier here")
      XCTAssertNil(model.recording)
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertNil(panel.controller.hotKeys.bindings[.nextWallpaper], "cancelling records nothing")
      XCTAssertNil(panel.controller.errors.actionError)

      // ⌘Esc is a combination, which the page refuses as a key no shortcut can use.
      model.begin(slot(.nextWallpaper))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_Escape), modifierFlags: [.command]))
      try await panel.waitUntil { panel.controller.errors.actionError != nil }
      XCTAssertEqual(
        panel.controller.errors.actionError,
        String(localized: "This key can’t be used for a shortcut. Try a letter, a number or a function key."))
      XCTAssertNil(panel.controller.hotKeys.bindings[.nextWallpaper])
    }
  }

  func testACombinationAnotherShortcutHoldsIsRefusedByThatShortcutsTitle() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      try await controller.setHotKey(.nextWallpaper, keyCode: UInt16(kVK_ANSI_N), modifierFlags: allThree)
      let model = recorder(panel)
      model.begin(slot(.previousWallpaper))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_ANSI_N), modifierFlags: allThree))
      try await panel.waitUntil { controller.errors.actionError != nil }
      XCTAssertTrue(
        controller.errors.actionError?.contains(HotKeyAction.nextWallpaper.title) == true,
        controller.errors.actionError ?? "")
      XCTAssertNil(controller.hotKeys.bindings[.previousWallpaper])
      XCTAssertNotNil(controller.hotKeys.bindings[.nextWallpaper], "the old binding stays")
    }
  }

  func testAFunctionKeyFromF13OnMayStandAloneAndOneBelowItMayNot() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      let model = recorder(panel)
      model.begin(slot(.toggleMute))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_F13), modifierFlags: []))
      try await panel.waitUntil { controller.hotKeys.bindings[.toggleMute] != nil }
      XCTAssertEqual(controller.hotKeys.bindings[.toggleMute]?.first?.label, "F13")
      model.begin(slot(.randomWallpaper))
      XCTAssertTrue(model.handle(keyCode: UInt16(kVK_F5), modifierFlags: []))
      try await panel.waitUntil { controller.errors.actionError != nil }
      XCTAssertNil(controller.hotKeys.bindings[.randomWallpaper])
    }
  }

  func testBeginningAnotherRowGivesWayAndEndingStopsRecording() async throws {
    try await withPanel { panel in
      let model = recorder(panel)
      model.begin(slot(.togglePlayback))
      model.begin(slot(.toggleMute))
      XCTAssertEqual(model.recording, slot(.toggleMute), "one row records at a time")
      model.cancel()
      XCTAssertNil(model.recording)
      XCTAssertEqual(model.focus, slot(.toggleMute))
      model.consumeFocus()
      model.begin(slot(.toggleMute))
      model.end()
      XCTAssertNil(model.recording, "the page left, or the window lost focus")
      XCTAssertEqual(model.focus, slot(.toggleMute), "ending without choosing moves nothing more")
    }
  }

  func testAPressOfARegisteredShortcutIsReadAsItsCombinationAndNeverRunsItsAction() async throws {
    try await withPanel { panel in
      let controller = panel.controller
      try await controller.setHotKey(.nextWallpaper, keyCode: UInt16(kVK_ANSI_N), modifierFlags: allThree)
      let model = recorder(panel)
      // Recording Previous, the user presses what Next already holds: the system hands that press
      // over as Next's shortcut, which the recorder reads as the keys, and the page refuses.
      model.begin(slot(.previousWallpaper))
      model.handleRegisteredPress(id: HotKeyAction.nextWallpaper.identifier)
      XCTAssertNil(model.recording)
      try await panel.waitUntil { controller.errors.actionError != nil }
      XCTAssertTrue(controller.errors.actionError?.contains(HotKeyAction.nextWallpaper.title) == true)

      // Recording Next again with its own keys is the same combination: no change, no error.
      controller.errors.clearAction()
      model.begin(slot(.nextWallpaper))
      model.handleRegisteredPress(id: HotKeyAction.nextWallpaper.identifier)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertNil(controller.errors.actionError)
      XCTAssertEqual(controller.hotKeys.bindings[.nextWallpaper]?.first?.label, "⌃⌥⌘N")

      // A shortcut that is not registered cannot be handed over.
      model.begin(slot(.randomWallpaper))
      model.handleRegisteredPress(id: HotKeyAction.openControlPanel.identifier)
      XCTAssertEqual(model.recording, slot(.randomWallpaper), "nothing to read")
    }
  }

  func testCarbonModifiersBecomeTheMatchingFlags() {
    typealias Model = ShortcutsRecorderModel
    XCTAssertEqual(Model.modifierFlags(carbon: 0), [])
    XCTAssertEqual(Model.modifierFlags(carbon: UInt32(cmdKey)), [.command])
    XCTAssertEqual(
      Model.modifierFlags(carbon: UInt32(controlKey | optionKey | cmdKey | shiftKey)),
      [.command, .option, .control, .shift])
    XCTAssertEqual(Model.modifierFlags(carbon: UInt32(optionKey | shiftKey)), [.option, .shift])
  }

  func testEveryActionHasARowItem() {
    for action in HotKeyAction.allCases {
      XCTAssertTrue(
        ShortcutsSettingsSection.items.contains { $0.id == ShortcutsSettingsSection.item(for: action).id }, "\(action)")
    }
    XCTAssertEqual(
      Set(HotKeyAction.allCases.map { ShortcutsSettingsSection.item(for: $0).id }).count, HotKeyAction.allCases.count)
  }
}
