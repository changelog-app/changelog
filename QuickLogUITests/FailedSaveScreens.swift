import UIKit
import XCTest

/// Only the real largest text shows it: a save failed and the parent can't reach Retry, because the warning is off
/// screen or under the pinned Stop. The entry is lost. The standard size: `TimerFailureTests`, in every round.
extension QuickLogScreenshotTests {
  @MainActor
  func testFailedSave() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-syntheticJournal", "-syntheticSaveFailure", "diaper", "-syntheticSaveFailure", "diaper",
        Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    let nursing = app.buttons["logNursing"]
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    reach(nursing, in: app.timelineList)
    startNursing("Left", in: app)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    assertPinned(app, "stopNursing", "switchSide")
    // Nobody scrolls back: the warnings float at the top, the newest first, and scroll by themselves.
    let failures = app.scrollViews["failedSaves"]
    let retry = app.buttons.matching(identifier: "failureRetry")
    for (count, kind) in ["wet", "dirty"].enumerated() {
      for _ in 0..<3 { drag(app.timelineList, from: 0.8, to: 0.2) }
      logFromPicker(kind, in: app)
      let newest = retry.matching(NSPredicate(format: "value BEGINSWITH[c] %@", kind)).firstMatch
      XCTAssertTrue(newest.waitForExistence(timeout: Self.busyTimeout), kind)
      XCTAssertEqual(retry.firstMatch.value as? String, newest.value as? String, kind)
      reach(newest, in: failures)
      XCTAssertLessThanOrEqual(newest.frame.maxY, dockTop(app) + 4)
      XCTAssertEqual(retry.count, count + 1)
    }
    XCTAssertTrue(app.buttons["failureDiscard"].firstMatch.exists)
    try shoot(app, scroll: app.timelineList, named: "save-failed-today-light-ax5-1")
    for left in [1, 0] {
      reach(retry.firstMatch, in: failures)
      tapWhenEnabled(retry.firstMatch)
      let done = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "count == %d", left), object: retry)
      XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: Self.busyTimeout), .completed)
    }
    stopNursing(in: app)
    let saved = element("lastDiaper", in: app)
    for _ in 0..<8 where !saved.exists { drag(app.timelineList, from: 0.8, to: 0.3) }
    XCTAssertTrue(saved.exists, "Retry did not save the diaper")
  }

  @MainActor
  private func logFromPicker(_ kind: String, in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["logAnything"])
    let diaper = app.buttons["logPicker.diaper"]
    let picker = app.scrollViews.containing(.button, identifier: "logPicker.bottle").firstMatch
    reach(diaper, in: picker)
    tapWhenEnabled(diaper)
    app.saveDiaper(kind)
  }
}
