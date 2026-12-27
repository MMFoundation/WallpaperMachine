import XCTest

@testable import WallpaperMachine

/// The words, symbol and help of the inspector's Apply button, and when it reapplies instead.
@MainActor
final class ApplyOfferTests: InspectorTestCase {
  func testTheButtonRestartsWhatTheTargetShowsAndOtherwiseApplies() {
    func reapplies(_ target: TargetDisplayOption?) -> Bool {
      ApplyOffer(
        wallpaperID: "a", shownID: target?.wallpaperID, canApply: true, isBusy: { _ in false }
      ).reapplies
    }
    XCTAssertTrue(reapplies(target(showing: "a")))
    XCTAssertFalse(reapplies(target(showing: "b")))
    XCTAssertFalse(reapplies(target()))
    XCTAssertFalse(reapplies(nil))
  }

  /// The offer carries the button's words and symbol, so every inspector draws Apply and Reapply
  /// alike: each its own label and symbol, and Apply never the Play symbol a rotation starts with.
  func testApplyAndReapplyCarryTheirOwnLabelAndSymbolAndApplyIsNotPlay() {
    let apply = ApplyOffer(wallpaperID: "a", shownID: "b", canApply: true, isBusy: { _ in false })
    let reapply = ApplyOffer(wallpaperID: "a", shownID: "a", canApply: true, isBusy: { _ in false })
    XCTAssertEqual(apply.systemImage, ApplyOffer.symbol)
    XCTAssertEqual(reapply.systemImage, ApplyOffer.reapplySymbol)
    XCTAssertNotEqual(apply.title, reapply.title)
    XCTAssertFalse(apply.title.isEmpty || reapply.title.isEmpty)
    XCTAssertNotEqual(apply.systemImage, "play.fill", "Play starts a rotation; applying is not playing")
    XCTAssertEqual(apply.help, apply.title, "with no display to name, the help is the label")
  }

  /// With a display to name, the help says where the wallpaper goes; the label, which VoiceOver's
  /// action and the UI tests read, stays the bare verb.
  func testTheHelpNamesTheTargetDisplayOnlyWhenTheOfferHasOne() {
    func offer(shown: String?, target: String?) -> ApplyOffer {
      ApplyOffer(wallpaperID: "a", shownID: shown, canApply: true, targetName: target, isBusy: { _ in false })
    }
    let unnamed = offer(shown: nil, target: nil)
    let named = offer(shown: nil, target: "Studio")
    XCTAssertEqual(unnamed.help, unnamed.title)
    XCTAssertTrue(named.help.contains("Studio"))
    XCTAssertEqual(named.title, unnamed.title, "the label does not grow with the name")
    XCTAssertEqual(named.systemImage, unnamed.systemImage)

    let reapply = offer(shown: "a", target: "Studio")
    XCTAssertTrue(reapply.help.contains("Studio"))
    XCTAssertNotEqual(reapply.help, named.help, "reapplying and applying say so in the help too")
    XCTAssertEqual(reapply.title, offer(shown: "a", target: nil).title)
  }
}
