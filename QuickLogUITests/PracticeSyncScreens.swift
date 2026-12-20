import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func capturePractice(
    _ app: XCUIApplication, mode: String, palette: Palette
  ) throws -> [XCTAttachment] {
    app.terminate()
    app.launchArguments = [
      "-syncPractice", "fake", "-qaJournal", UUID().uuidString, "-qaNow", "2026-01-05T12:00",
      "-nightPalette", palette == .night ? "on" : "off", "-bottleVolumeUnit", "milliliters",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    if mode == "ax" {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    app.launch()
    XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 10))
    if mode == "ax" {
      let ax5 = app.descendants(matching: .any).matching(identifier: "qaProbe")
        .matching(NSPredicate(format: "value CONTAINS %@", "ax5=true")).firstMatch
      XCTAssertTrue(ax5.waitForExistence(timeout: 10), "Expected Accessibility 5")
    }

    let attribution = "by Partner. Synced."
    let today = app.descendants(matching: .any).matching(identifier: "lastDiaper")
      .matching(NSPredicate(format: "label CONTAINS[c] %@", attribution)).firstMatch
    let scroll = app.scrollViews.firstMatch
    let dock = mode == "ax" ? nil : app.buttons["logBottle"]
    if let dock { XCTAssertTrue(dock.waitForExistence(timeout: 10)) }
    revealPracticeRow(today, in: app, dock: dock)
    let todayShot = try capture(
      app, scroll: scroll, named: "quick-log-\(mode)-practice", palette: palette)

    app.tabBars.buttons["Timeline"].tap()
    let synced = app.descendants(matching: .any).matching(identifier: "syncSummary")
      .matching(NSPredicate(format: "label == %@", "All entries synced")).firstMatch
    XCTAssertTrue(synced.waitForExistence(timeout: 10), "Expected confirmed Timeline header")
    let matchesPartnerUpload = NSPredicate(
      format: "label BEGINSWITH %@ AND value CONTAINS[c] %@",
      "Bottle, 120 milliliters, formula", attribution)
    let rows = app.buttons.matching(identifier: "timelineRow")
    let timeline = rows.matching(matchesPartnerUpload).firstMatch
    revealPracticeRow(timeline, in: app)
    let timelineShot = try capture(
      app, scroll: scroll, named: "timeline-\(mode)-practice", palette: palette)
    var shots = [todayShot, timelineShot]
    if mode == "light" || mode == "night" {
      app.terminate()
      shots += try captureCaregivers(palette)
    }
    return shots
  }

  @MainActor
  private func revealPracticeRow(
    _ row: XCUIElement, in app: XCUIApplication, dock: XCUIElement? = nil
  ) {
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<12 {
      let top = max(scroll.frame.minY, app.navigationBars.firstMatch.frame.maxY)
      let bottom = min(scroll.frame.maxY, dock?.frame.minY ?? app.tabBars.firstMatch.frame.minY)
      let bounds = CGRect(
        x: scroll.frame.minX, y: top, width: scroll.frame.width, height: bottom - top)
      if row.exists, row.isHittable, !row.frame.isEmpty, bounds.contains(row.frame) { return }
      let visible = (bottom - scroll.frame.minY) / scroll.frame.height
      drag(scroll, from: visible * 0.75, to: visible * 0.42)
    }
    XCTFail("Practice row not fully visible: \(row)")
  }
}
