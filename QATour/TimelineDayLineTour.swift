import UIKit
import XCTest

extension QATourTests {
  @MainActor
  func timelineDayLine(at mode: Mode) {
    launchDayLine(mode)
    step(mode == .ax5 ? "timeline-dayline-ax5" : "timeline-dayline", flow: "timeline") {
      let line = try openTimelineDayLine()
      if mode == .ax5 { showFoldedDayLine(line) }
      let value = line.value as? String ?? ""
      if mode == .dark { XCTAssertEqual(line.label, "Tonight") }
      XCTAssertTrue(value.contains("1 in progress."), value)
      XCTAssertTrue(value.contains(mode == .dark ? "Last feed 12:32" : "Last feed 12:36"), value)
    }
    if mode == .light {
      step("timeline-dayline-tapped", flow: "timeline") {
        let line = element("timelineDayLine")
        _ = try XCTUnwrap(line.exists ? line : nil, "Timeline day line missing")
        let diaper = dayLineRow(label: "Diaper, wet", time: "1:08")
        XCTAssertFalse(
          diaper.exists && dayLineViewport.intersects(diaper.frame),
          "Target row must start offscreen")
        tapDayLine(line, atMinute: 68, y: 47)
        assertDayLineSelection(diaper)

        launchDayLine(.light)
        let bottleLine = try openTimelineDayLine()
        let bottle = dayLineRow(label: "Bottle, 120 ", time: "12:36")
        tapDayLine(bottleLine, atMinute: 756, y: 16)
        XCTAssertTrue(
          bottle.wait(for: \.isSelected, toEqual: true, timeout: 4),
          "Day line did not highlight the 12:36 PM bottle")
      }
    }
    launchDayLine(mode, nearHour: true)
    step("timeline-dayline-near-hour", flow: "timeline") {
      let line = try openTimelineDayLine()
      XCTAssertTrue(line.label.hasPrefix("Day line,"), "Capture must show the full-day axis")
      if mode == .ax5 { showFoldedDayLine(line) }
    }
  }

  @MainActor
  private func showFoldedDayLine(_ line: XCUIElement) {
    let scroll = app.timelineList
    for _ in 0..<8 where !dayLineViewport.contains(line.frame) {
      drag(scroll, from: 0.65, to: 0.48)
    }
    XCTAssertTrue(dayLineViewport.contains(line.frame), "Both day-line plots must be visible")
    XCTAssertGreaterThan(line.frame.height, 78, "AX5 did not fold the AM and PM plots")
  }

  @MainActor
  private func launchDayLine(_ mode: Mode, nearHour: Bool = false) {
    let original = mode == .dark ? "2025-12-15T03:12" : "2025-12-14T14:41"
    launch(
      mode,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaDayLineFixture", "YES",
        "-qaNow", nearHour ? "2025-12-15T06:05" : original,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        "-nextFeedEstimateMode", "fixed", "-nextFeedIntervalMinutes", "180",
        "-bottleVolumeUnit", "milliliters",
      ] + (nearHour ? ["-qaDayLineNearHour", "YES"] : [])
        // Larger phones show the last six hours on top instead of the newest day's line.
        + (mode == .ax5 ? [] : ["-qaSmallPhone", "YES"]))
  }

  @MainActor
  private func openTimelineDayLine() throws -> XCUIElement {
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    app.showEntries()
    let line = element("timelineDayLine")
    return try XCTUnwrap(
      line.waitForExistence(timeout: 10) ? line : nil, "Timeline day line missing")
  }

  @MainActor
  private var dayLineViewport: CGRect {
    let top = app.navigationBars.firstMatch.frame.maxY
    var bottom = app.tabBars.firstMatch.frame.minY
    let tray = element("pinnedTray")
    if tray.exists { bottom = min(bottom, tray.frame.minY) }
    return CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: max(0, bottom - top))
  }

  @MainActor
  private func dayLineRow(label: String, time: String) -> XCUIElement {
    app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@ AND value BEGINSWITH %@", label, time))
      .firstMatch
  }

  @MainActor
  private func tapDayLine(_ line: XCUIElement, atMinute minute: CGFloat, y vertical: CGFloat) {
    let horizontal = 12 + (line.frame.width - 24) * minute / (24 * 60)
    line.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: horizontal, dy: vertical)).tap()
  }

  @MainActor
  private func assertDayLineSelection(_ row: XCUIElement) {
    XCTAssertTrue(
      row.wait(for: \.isSelected, toEqual: true, timeout: 4),
      "Day line did not highlight the matching row")
    XCTAssertTrue(
      row.wait(for: \.isHittable, toEqual: true, timeout: 4),
      "Day line did not scroll the row into view")
  }
}
