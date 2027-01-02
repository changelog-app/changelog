import UIKit
import XCTest

/// Takes the idea's pictures: the question at the end of the introduction and over Settings, and the switch.
extension QuickLogScreenshotTests {
  @MainActor
  func testReports() throws {
    try captureLastPage()
    try captureUpdate()
  }

  @MainActor
  private func captureLastPage() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaFirstRun", "YES", "--fake-account-signed-out", "-qaReports", "YES",
      ] + Self.english)
    app.leaveFirstRun(endsWith: "Share crash and usage reports?")
    XCTAssertTrue(app.buttons["reportsShare"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "reports-first-run-light")
    tapWhenEnabled(app.buttons["reportsDecline"])
    assertEmptyLog(in: app)
    openSettings("shareReports", switch: false, in: app)
    app.terminate()
  }

  /// With the app before the question existed: never on Today or Trends, once in Settings.
  @MainActor
  private func captureUpdate() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaReports", "YES",
      ] + Self.english)
    logDiaper("wet", in: app)
    tapWhenEnabled(app.buttons["trendsTab"])
    tapWhenEnabled(app.buttons["settings"])
    let share = app.buttons["reportsShare"]
    XCTAssertTrue(share.waitForExistence(timeout: Self.busyTimeout), "Nobody asked in Settings")
    try shoot(app, named: "reports-question-light")
    tapWhenEnabled(share)
    openSettings("shareReports", switch: true, in: app)
    try shoot(app, scroll: app.scrollViews["settingsScroll"], named: "reports-switch-light")
    app.terminate()

    app.launchArguments += [
      Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    let journal = try XCTUnwrap(app.launchArguments.firstIndex(of: "-qaJournal"))
    app.launchArguments[journal + 1] = UUID().uuidString
    app.launch()
    tapWhenEnabled(app.buttons["settings"])
    XCTAssertTrue(share.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "reports-ax5-light")
    app.terminate()
  }

  @MainActor
  private func openSettings(_ id: String, switch isOn: Bool, in app: XCUIApplication) {
    openSettings(in: app)
    let (toggle, scroll) = (app.switches[id], app.scrollViews["settingsScroll"])
    reach(toggle, in: scroll)
    drag(scroll, from: 0.7, to: 0.4)
    XCTAssertLessThan(toggle.frame.maxY, app.dockTop, "The bar covers the switch")
    XCTAssertTrue(toggle.waitForValue(isOn ? "1" : "0"), "The switch says something else")
  }
}
