import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testNewerEntriesLight() throws { try captureNewerEntries(.light) }

  @MainActor
  func testNewerEntriesDark() throws { try captureNewerEntries(.dark) }

  @MainActor
  private func captureNewerEntries(_ palette: Palette) throws {
    let mode = palette.rawValue
    let app = try openCaregivers(
      palette, role: "owner",
      extra: [
        "-qaNewerFixture", "mixed", "-qaNow", "2026-01-05T12:00", "-qaSharingStatus", "synced",
        "-bottleVolumeUnit", "milliliters",
      ])
    tapWhenEnabled(app.buttons["caregiverCreate"])
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    let status = app.buttons.matching(identifier: "caregiverSyncStatus")
      .matching(NSPredicate(format: "value BEGINSWITH %@", "Shared with Sage · Synced")).firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: Self.busyTimeout))
    let headline = "2 entries need a newer version of Changelog."
    let notice = newerNotice(in: app, headline: headline)
    XCTAssertGreaterThanOrEqual(notice.frame.minY, status.frame.maxY)
    let caregivers = try captureRow(
      notice, in: app, name: "newer-caregivers-\(mode)", palette: palette)
    tapWhenEnabled(status)
    let state = element("caregiverSyncState", in: app)
    XCTAssertTrue(state.waitForExistence(timeout: Self.busyTimeout))
    let detail = newerNotice(in: app, headline: headline)
    XCTAssertGreaterThanOrEqual(detail.frame.minY, state.frame.maxY)
    tapWhenEnabled(app.navigationBars["Sync status"].buttons.firstMatch)
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsDone"])
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let summary = element("syncSummary", in: app)
    waitForLabel(summary, "All entries synced", in: app)
    let band = newerNotice(in: app, headline: headline)
    XCTAssertGreaterThanOrEqual(band.frame.minY, summary.frame.maxY)
    let row = app.buttons.matching(identifier: "timelineRow").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertLessThanOrEqual(band.frame.maxY, row.frame.minY)
    let timeline = try captureRow(band, in: app, name: "newer-band-\(mode)", palette: palette)
    tapWhenEnabled(app.tabBars.buttons["Today"])
    tapWhenEnabled(app.buttons["settings"])
    let result = blockedExport(in: app, headline: headline)
    let blocked = try captureRow(result, in: app, name: "newer-export-\(mode)", palette: palette)
    app.terminate()
    let empty = try captureNewerEmpty(palette)
    [caregivers, timeline, blocked, empty].forEach(add)
  }

  @MainActor
  private func blockedExport(in app: XCUIApplication, headline: String) -> XCUIElement {
    let export = app.buttons["settingsExport"]
    let scroll = app.scrollViews["settingsScroll"]
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<12 where !export.isHittable { drag(scroll, from: 0.8, to: 0.25) }
    tapWhenEnabled(export)
    let result = element("backupResult", in: app)
    waitForLabel(
      result,
      """
      \(headline) Update the app to export this backup. Your entries are still on this iPhone. \
      No file was created.
      """, in: app)
    XCTAssertFalse(app.buttons["backupShare"].exists)
    XCTAssertFalse(element("backupCount", in: app).exists)
    return result
  }

  @MainActor
  private func newerNotice(in app: XCUIApplication, headline: String) -> XCUIElement {
    let notices = app.descendants(matching: .any).matching(identifier: "newerEntriesNotice")
    let notice = notices.firstMatch
    waitForLabel(notice, "\(headline) Update the app to see everything.", in: app)
    XCTAssertEqual(notices.count, 1)
    XCTAssertFalse(app.staticTexts["No entries yet."].exists)
    return notice
  }

  @MainActor
  private func captureNewerEmpty(_ palette: Palette) throws -> XCTAttachment {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNewerFixture", "empty", "-qaNow", "2026-01-05T12:00",
        "-qaCaregivers", "owner", "--fake-account-signed-in", "-AppleLocale", "en_US",
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    let ax5 = app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(NSPredicate(format: "value CONTAINS %@", "ax5=true")).firstMatch
    XCTAssertTrue(ax5.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let headline = "1 entry needs a newer version of Changelog."
    let notice = newerNotice(in: app, headline: headline)
    let spoken = notice.label
    XCTAssertFalse(app.buttons["timelineRow"].exists)
    XCTAssertTrue(app.buttons["addEntry"].isEnabled)
    let shot = try captureRow(
      notice, in: app, name: "newer-empty-ax5-\(palette.rawValue)", palette: palette)
    tapWhenEnabled(app.tabBars.buttons["Today"])
    tapWhenEnabled(app.buttons["settings"])
    let link = app.buttons["settingsCaregivers"]
    XCTAssertTrue(link.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue((link.value as? String)?.hasSuffix(spoken) == true)
    tapWhenEnabled(link)
    XCTAssertTrue(newerNotice(in: app, headline: headline).isHittable)
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    let result = blockedExport(in: app, headline: headline)
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<4 where result.frame.maxY > scroll.frame.maxY { scroll.swipeUp() }
    XCTAssertLessThanOrEqual(result.frame.maxY, scroll.frame.maxY)
    return shot
  }
}
