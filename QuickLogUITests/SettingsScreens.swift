import XCTest

/// Only the whole way shows it: after Erase this iPhone, private entries are still on screen or in the file, or the
/// parent never sees that the shared log may still hold this iPhone.
extension QuickLogScreenshotTests {
  @MainActor
  func testErasePhone() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "--fake-account-signed-in", "--fake-account-erase-unconfirmed",
      ] + Self.english)
    logDiaper("wet", in: app)
    XCTAssertTrue(element("lastDiaper", in: app).waitForExistence(timeout: Self.busyTimeout))

    openSettings(in: app)
    let scroll = app.scrollViews["settingsScroll"]
    try shoot(app, scroll: scroll, named: "settings-light")
    let policy = element("privacyPolicy", in: app)
    reach(policy, in: scroll)
    drag(scroll, from: 0.7, to: 0.4)
    XCTAssertLessThan(policy.frame.maxY, app.dockTop, "The bar covers the privacy policy")
    try shoot(app, scroll: scroll, named: "settings-about-light")
    scroll.swipeDown()
    openSettings("erase-phone", in: app)
    confirmErase(in: app)
    let warning = element("firstRunText", in: app)
    XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(warning.label.contains("Couldn't confirm"), "Claims too much: \(warning.label)")
    try shoot(app, named: "settings-erase-light")
    app.terminate()
    // The fake account forgets the erase and starts as its argument says. `testFirstRun` sees it signed out.
    let account = try XCTUnwrap(app.launchArguments.firstIndex(of: "--fake-account-signed-in"))
    app.launchArguments[account] = "--fake-account-signed-out"
    app.launch()
    XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout), "The warning was lost")
    XCTAssertTrue(warning.label.contains("Couldn't confirm"), warning.label)
    tapWhenEnabled(app.buttons["firstRunNext"])
    XCTAssertTrue(
      app.buttons["accountSignIn"].waitForExistence(timeout: Self.busyTimeout), "Still signed in")
    app.leaveFirstRun()
    assertEmptyLog(in: app)
    app.terminate()
    app.launch()
    assertEmptyLog(in: app)
  }

  @MainActor
  func confirmErase(in app: XCUIApplication) {
    // iOS exposes the confirmation as nested buttons with the same identifier, or drops the identifier.
    let buttons = app.sheets.firstMatch.buttons
    let confirm = buttons.matching(identifier: "confirm-erase-phone").firstMatch
    tapWhenEnabled(
      confirm.waitForExistence(timeout: 2)
        ? confirm : buttons.matching(identifier: "Erase this iPhone").firstMatch)
  }
}
