import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testSettingsStaysOpenAcrossDynamicTypeBoundary() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaTestDynamicType", "YES",
        "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
      ])
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    gear.tap()
    let settings = app.navigationBars["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    let probe = app.descendants(matching: .any).matching(identifier: "qaProbe")
    for size in ["accessibility1", "large"] {
      app.open(try XCTUnwrap(URL(string: "changelog://qa-text-size/\(size)")))
      let resized = probe.matching(NSPredicate(format: "value CONTAINS %@", "size=\(size);"))
      XCTAssertTrue(resized.firstMatch.waitForExistence(timeout: 10), "Expected text size \(size)")
      XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings closed at \(size)")
    }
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
