import UIKit
import XCTest

/// The estimate once its time has passed (`docs/design/around-now-addendum.md`).
extension QuickLogScreenshotTests {
  @MainActor
  func testAroundNow() throws {
    let first = try launchAroundNow("2026-01-05T06:25")
    try assertCard(in: first, title: "around now", detail: "Every 3 hours, from your setting")
    try shoot(first, named: "around-now-first-light")
    first.terminate()

    // Larger phones show the last six hours on top instead of the newest day's line.
    let app = try launchAroundNow("2026-01-05T12:00", extra: ["-qaSmallPhone", "YES"])
    try assertCard(in: app, title: "around now", detail: "No feed logged since 3:20 AM")
    try shoot(app, named: "around-now-app-light")
    app.showEntries()
    let line = element("timelineDayLine", in: app)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    let spoken = line.value as? String ?? ""
    XCTAssertTrue(spoken.hasSuffix("Next feed estimate: around now."), spoken)
    app.showTop()
    tapWhenEnabled(app.buttons["nextFeedEstimate"])
    let passed = app.staticTexts["That time has passed."]
    XCTAssertTrue(passed.waitForExistence(timeout: Self.busyTimeout))
    let heading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Around 6:20'"))
    XCTAssertTrue(heading.firstMatch.exists)
    try shoot(app, named: "around-now-details-light")
    app.terminate()

    // The next day names the date, which makes the longest line.
    let largest = try launchAroundNow(
      "2026-01-06T12:00",
      extra: [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    let card = largest.buttons["nextFeedEstimate"]
    for _ in 0..<8 where !card.exists || card.frame.maxY > dockTop(largest) {
      drag(largest.journalScroll, from: 0.68, to: 0.3)
    }
    try assertCard(
      in: largest, title: "around now", detail: "No feed logged since January 5 at 3:20 AM")
    try shoot(largest, named: "around-now-ax5-light")
    let folded = element("timelineDayLine", in: largest)
    for _ in 0..<4 where !folded.exists || folded.frame.maxY > dockTop(largest) {
      drag(largest.journalScroll, from: 0.6, to: 0.3)
    }
    try shoot(largest, named: "around-now-ax5-line-light")
    largest.terminate()
    try captureThreeDays()
    try captureAroundNowWidgets()
  }

  /// Every text that names the period or the number of feeds it needs.
  @MainActor
  private func captureThreeDays() throws {
    for (state, reason) in [
      ("threeDays", "Automatic needs at least 9 feeds in 72 hours"),
      ("long", "Long gaps need 10"), ("band", "The typical gap was"),
    ] {
      let app = try launchAroundNow("2026-01-06T13:10", fixture: state, mode: "automatic")
      tapWhenEnabled(app.buttons["nextFeedEstimate"])
      let text = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
      XCTAssertTrue(text.waitForExistence(timeout: Self.busyTimeout), reason)
      try shoot(app, named: "around-now-\(state.lowercased())-light")
      if state == "band" {
        tapWhenEnabled(app.buttons["estimateSettings"])
        let interval = app.buttons["feedInterval"]
        XCTAssertTrue(interval.waitForExistence(timeout: Self.busyTimeout))
        let settings = app.scrollViews["settingsScroll"]
        for _ in 0..<4 where !app.canTap(interval) { drag(settings, from: 0.6, to: 0.45) }
        try shoot(app, named: "around-now-settings-light")
      }
      app.terminate()
    }
  }

  @MainActor
  private func launchAroundNow(
    _ now: String, fixture: String = "aroundNow", mode: String = "fixed", extra: [String] = []
  ) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaEstimateFixture", fixture,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        "-nextFeedEstimateMode", mode, "-nextFeedIntervalMinutes", "180",
      ] + extra)
  }

  @MainActor
  private func assertCard(in app: XCUIApplication, title: String, detail: String) throws {
    let card = app.buttons["nextFeedEstimate"]
    XCTAssertTrue(card.waitForExistence(timeout: Self.busyTimeout))
    let label = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    XCTAssertTrue(label.hasPrefix("Next feed estimate: \(title). \(detail)"), label)
  }

  @MainActor
  private func captureAroundNowWidgets() throws {
    let app = XCUIApplication()
    for mode in ["light", "dark"] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + widgetFaceArguments("idle", mode: mode) + ["-qaAroundNowBoard", "YES"]
      app.launch()
      let board = element("around-now-board", in: app)
      XCTAssertTrue(board.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertTrue(
        element("around-now-next-feed", in: app).label.hasSuffix("Estimated feed around now."))
      XCTAssertTrue(
        element("around-now-care-times", in: app).label
          .hasSuffix("Next feed estimate: around now."))
      let attachment = XCTAttachment(screenshot: board.screenshot())
      attachment.name = "around-now-widgets-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }
}
