import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func testSheetsStayOpenAcrossDynamicTypeBoundary() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaTestDynamicType", "YES",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ])
    XCTAssertTrue(sizeProbe("large", in: app).waitForExistence(timeout: 10))
    try checkTodaySheetsAcrossDynamicType(in: app)
    try checkJournalSheetsAcrossDynamicType(in: app)
  }

  @MainActor
  private func checkTodaySheetsAcrossDynamicType(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.navigationBars["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    let caregiversLink = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !caregiversLink.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(caregiversLink)
    let caregivers = app.navigationBars["Caregivers"]
    try acrossSizeBoundary(in: app, retaining: caregivers)
    tapWhenEnabled(caregivers.buttons.firstMatch)
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    tapWhenEnabled(app.buttons["settingsDone"])

    tapWhenEnabled(app.buttons["logBottle"])
    let clear = app.buttons["Clear amount"]
    if clear.exists { clear.tap() }
    let amount = element("amountValue", in: app)
    tapWhenEnabled(amount)
    let field = app.textFields["bottleAmount"]
    tapWhenEnabled(field)
    field.typeText("75")
    tapWhenEnabled(app.buttons["Done"])
    XCTAssertEqual(amount.value as? String, "75 milliliters")
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Bottle"]) {
      XCTAssertEqual(amount.value as? String, "75 milliliters")
    }
    tapWhenEnabled(app.buttons["Cancel"])
  }

  @MainActor
  private func checkJournalSheetsAcrossDynamicType(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logDiaper"])
    tapWhenEnabled(app.buttons["Wet"])
    assertSavedRow("lastDiaper", prefix: "Diaper, wet", in: app)
    tapWhenEnabled(app.buttons["logNursing"])
    tapWhenEnabled(app.buttons["Left"])
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let diaper = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, wet")).firstMatch
    tapWhenEnabled(diaper)
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Edit entry"])
    tapWhenEnabled(app.buttons["Cancel"])

    tapWhenEnabled(app.tabBars.buttons["Growth"])
    tapWhenEnabled(app.buttons["addMeasurement"])
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Add measurement"])
    tapWhenEnabled(app.buttons["Cancel"])

    let tray = element("pinnedTray", in: app)
    let stop = app.buttons.matching(identifier: "stopNursing")
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Growth"]) {
      XCTAssertEqual(stop.count, 1, "Expected one running-feed control")
      if sizeProbe("accessibility1", in: app).exists {
        XCTAssertTrue(tray.exists)
        XCTAssertTrue(tray.frame.contains(stop.firstMatch.frame))
        let gap = app.tabBars.firstMatch.frame.minY - tray.frame.maxY
        XCTAssertLessThan(gap, 44, "Unexpected space for a second accessory")
      } else {
        XCTAssertFalse(tray.exists, "Standard text size should use the native accessory")
        XCTAssertFalse(stop.firstMatch.frame.isEmpty)
      }
    }
  }

  @MainActor
  func testSettingsStaysOpenDuringDynamicTypeAudit() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
      ])
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.navigationBars["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    setTextSize("accessibility1")  // Ignored without -qaTestDynamicType.
    XCTAssertTrue(sizeProbe("large", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(settings.exists)

    var findings: [String] = []
    do {
      try app.performAccessibilityAudit(for: .dynamicType) { issue in
        findings.append(issue.compactDescription)
        return true
      }
    } catch {
      findings.append("Audit error: \(error)")
    }
    if !findings.isEmpty {
      let attachment = XCTAttachment(string: findings.joined(separator: "\n"))
      attachment.name = "Settings Dynamic Type audit"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings closed during the audit")
  }

  @MainActor
  private func acrossSizeBoundary(
    in app: XCUIApplication, retaining element: XCUIElement, check: () -> Void = {}
  ) throws {
    XCTAssertTrue(element.waitForExistence(timeout: 10))
    for size in ["accessibility1", "large"] {
      setTextSize(size)
      XCTAssertTrue(sizeProbe(size, in: app).waitForExistence(timeout: 10), "Expected \(size)")
      XCTAssertTrue(element.waitForExistence(timeout: 5), "\(element) closed at \(size)")
      check()
    }
  }

  /// In the running app: `XCUIApplication.open(_:)` relaunches it and closes every sheet (run 50566378877).
  private func setTextSize(_ size: String) {
    notify_post("com.kivarsha.changelog.qa-text-size.\(size)")
  }

  @MainActor
  private func sizeProbe(_ size: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(NSPredicate(format: "value CONTAINS %@", "size=\(size);")).firstMatch
  }

  @MainActor
  func captureSettings(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-nextFeedIntervalMinutes", "0", "-AppleLocale", "en_US",
      ])
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    XCTAssertEqual(gear.label, "Settings")
    XCTAssertFalse(element("versionFooter", in: app).exists)

    if palette == .light {
      add(
        try capture(
          app, scroll: app.scrollViews.firstMatch, named: "settings-gear", palette: .light))
    }

    gear.tap()
    try captureSettingsSheet(in: app, named: "settings-\(palette.rawValue)", palette: palette)
    if palette == .light {
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap")
      relaunchAtAX5(app)
      XCTAssertTrue(gear.waitForExistence(timeout: 10))
      gear.tap()
      try captureSettingsSheet(in: app, named: "settings-ax5", palette: .light)
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap-ax5")
    }
    app.terminate()
  }

  @MainActor
  private func captureEstimateSettings(in app: XCUIApplication, named name: String) throws {
    let estimate = app.buttons["nextFeedEstimate"]
    XCTAssertTrue(estimate.waitForExistence(timeout: 10))
    XCTAssertTrue(estimate.label.contains("Next feed estimate is off"))
    XCTAssertTrue(estimate.label.contains("Turn it on in Settings."))
    let today = app.scrollViews.firstMatch
    for _ in 0..<4 where !estimate.isHittable { drag(today, from: 0.45, to: 0.25) }
    XCTAssertTrue(estimate.isHittable)
    XCTAssertGreaterThanOrEqual(estimate.frame.height, 44)
    estimate.tap()
    try captureSettingsSheet(in: app, named: name, palette: .light, focusEstimate: true)
  }

  @MainActor
  private func captureSettingsSheet(
    in app: XCUIApplication, named name: String, palette: Palette, focusEstimate: Bool = false
  ) throws {
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
    let scroll = app.scrollViews["settingsScroll"]
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    if focusEstimate {
      XCTAssertTrue(app.switches["estimateEnabled"].isHittable)
    } else {
      XCTAssertTrue(app.buttons["settingsAccount"].isHittable)
      XCTAssertTrue(app.buttons["settingsCaregivers"].exists)
    }
    add(try capture(app, scroll: scroll, named: name, palette: palette))
  }
}
