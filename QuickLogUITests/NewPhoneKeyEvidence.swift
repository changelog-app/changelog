import XCTest
import notify

/// Only the whole way shows it: after the wrong code in the introduction a parent is stuck there, or Settings no
/// longer leads back to the log.
extension QuickLogScreenshotTests {
  @MainActor
  func testNewPhoneKey() throws {
    try skipAfterWrongCode()
    try startOverInFirstRun()
    try waitAtLargestText()
    try shootTwoLogs()
    try loseKeyAsOwner()
    try joinAsPartnerWithCode()
  }

  @MainActor
  private func skipAfterWrongCode() throws {
    let app = try launchWithoutKey(firstRun: true)
    tapWhenEnabled(app.buttons["logReturnScan"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    XCTAssertTrue(
      element("logReturnRefusal", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "new-key-refusal-light")
    for id in ["firstRunNext", "firstRunSkip", "firstRunStart", "firstRunSkip", "firstRunSkip"] {
      tapWhenEnabled(app.buttons[id])
    }

    openSettings("settingsAccount", in: app)
    let page = app.scrollViews.firstMatch
    XCTAssertTrue(app.buttons["logReturnScan"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: page, named: "new-key-account-light")
    goBack(from: "Account", in: app)
    tapWhenEnabled(app.buttons["settingsCaregivers"])
    XCTAssertTrue(
      app.buttons["logReturnScan"].waitForExistence(timeout: Self.busyTimeout),
      "Settings has no way back to the log")
    try shoot(app, scroll: page, named: "new-key-page-light")
    try shootGiveUp("logReturnStartNew", named: "new-key-give-up-partner-light", in: app)
    tapWhenEnabled(app.alerts.buttons["Leave the old log"])
    XCTAssertTrue(app.buttons["caregiverSubmit"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: page, named: "new-key-create-light")
    app.terminate()
  }

  @MainActor
  private func startOverInFirstRun() throws {
    let app = try launchWithoutKey(firstRun: true, extra: ["-qaCamera", "explain"])
    tapWhenEnabled(app.buttons["logReturnScan"])
    XCTAssertTrue(
      app.buttons["caregiverCameraContinue"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "new-key-camera-light")
    tapWhenEnabled(app.buttons["caregiverCameraContinue"])
    XCTAssertTrue(app.buttons["caregiverFakeScan"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "new-key-scanner-light")
    tapWhenEnabled(app.buttons["Cancel"])
    reach(app.buttons["logReturnStartNew"], in: app.scrollViews["firstRunBody"])
    try shoot(app, named: "new-key-first-run-light")
    tapWhenEnabled(app.buttons["logReturnStartNew"])
    tapWhenEnabled(app.alerts.buttons["Leave the old log"])
    XCTAssertTrue(app.buttons["firstRunJoinClose"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "new-key-first-run-create-light")
    app.terminate()
  }

  @MainActor
  private func waitAtLargestText() throws {
    let app = try launchWithoutKey(extra: [
      Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ])
    openSettings("settingsCaregivers", in: app)
    let page = app.scrollViews.firstMatch
    XCTAssertTrue(app.buttons["logReturnScan"].waitForExistence(timeout: Self.busyTimeout))
    reach(app.buttons["logReturnScan"], in: page)
    try shoot(app, scroll: page, named: "new-key-ax5-light")
    notify_post("com.kivarsha.changelog.qa-key-arrives")
    XCTAssertTrue(
      app.buttons["logReturnUse"].waitForExistence(timeout: Self.busyTimeout),
      "The page doesn't go on when the key comes")
    app.terminate()
  }

  @MainActor
  private func shootTwoLogs() throws {
    let app = try launchWithoutKey("twoLocked", extra: ["-qaCamera", "denied"])
    openSettings("settingsCaregivers", in: app)
    let scan = app.buttons["logReturnScan"].firstMatch
    XCTAssertTrue(scan.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "new-key-two-logs-light")
    tapWhenEnabled(scan)
    XCTAssertTrue(
      app.staticTexts["Camera access is off"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "new-key-camera-off-light")
    app.terminate()
  }

  @MainActor
  private func loseKeyAsOwner() throws {
    let app = try openCaregivers(role: "owner", extra: ["-qaKeyLost", "YES"])
    let page = app.scrollViews.firstMatch
    tapWhenEnabled(app.buttons["caregiverCreate"])
    reach(app.buttons["caregiverSubmit"], in: page)
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    let startNew = app.buttons["caregiverStartNew"]
    reach(startNew, in: page)
    try shoot(app, scroll: page, named: "new-key-lost-light")
    try shootGiveUp("caregiverStartNew", named: "new-key-give-up-owner-light", in: app)
    tapWhenEnabled(app.alerts.buttons["Cancel"])

    tapWhenEnabled(app.buttons["caregiverScanKey"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    XCTAssertTrue(startNew.waitForNonExistence(timeout: Self.busyTimeout))
    reach(app.buttons["caregiverShowKey"], in: page)
    try shoot(app, scroll: page, named: "new-key-row-owner-light")
    app.terminate()
  }

  @MainActor
  private func joinAsPartnerWithCode() throws {
    let app = try openCaregivers(role: "join", extra: ["-qaInvalidScan", "stranger"])
    let page = app.scrollViews.firstMatch
    tapWhenEnabled(app.buttons["caregiverJoin"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    XCTAssertTrue(element("caregiverError", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: page, named: "new-key-stranger-light")
    tapWhenEnabled(app.buttons["caregiverScanAgain"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    reach(app.buttons["caregiverSubmit"], in: page)
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    tapWhenEnabled(app.buttons["caregiverAdd"])

    let code = app.buttons["caregiverShowKey"]
    XCTAssertTrue(code.waitForExistence(timeout: Self.busyTimeout))
    reach(code, in: page)
    try shoot(app, scroll: page, named: "new-key-row-partner-light")
    tapWhenEnabled(code)
    reach(app.buttons["caregiverHideKey"], in: page)
    XCTAssertTrue(
      app.frame.contains(element("caregiverKeyQR", in: app).frame), "The code is cut off")
    drag(page, from: 0.6, to: 0.4)
    try shoot(app, scroll: page, named: "new-key-code-light")
    app.terminate()
  }

  @MainActor
  private func launchWithoutKey(
    _ state: String = "locked", firstRun: Bool = false, extra: [String] = []
  ) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaLogReturn", state, "--fake-account-signed-in",
      ] + (firstRun ? ["-qaFirstRun", "YES", "-qaCustomizeSuite", UUID().uuidString] : [])
        + Self.english + extra)
  }

  /// An open alert keeps its colors, so each mode opens its own. Leaves it open.
  @MainActor
  private func shootGiveUp(_ button: String, named name: String, in app: XCUIApplication) throws {
    let alert = app.alerts.firstMatch
    try shoot(
      app, scroll: alert, named: name,
      enter: { mode in
        if alert.exists { tapWhenEnabled(alert.buttons["Cancel"]) }
        show(mode)
        reach(app.buttons[button], in: app.scrollViews.firstMatch)
        tapWhenEnabled(app.buttons[button])
        XCTAssertTrue(alert.waitForExistence(timeout: Self.busyTimeout))
      })
  }
}
