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
    openSettings("erase-phone", in: app)
    confirmErase(in: app)
    let warning = element("erase-phone-result", in: app)
    XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(warning.label.contains("Couldn't confirm"), "Claims too much: \(warning.label)")
    reach(warning, in: scroll)
    try shoot(app, scroll: scroll, named: "settings-erase-light")
    closeSettings(in: app)
    assertEmptyLog(in: app)
    app.terminate()
    app.launch()
    assertEmptyLog(in: app)
  }

  @MainActor
  private func confirmErase(in app: XCUIApplication) {
    // iOS exposes the confirmation as nested buttons with the same identifier, or drops the identifier.
    let buttons = app.sheets.firstMatch.buttons
    let confirm = buttons.matching(identifier: "confirm-erase-phone").firstMatch
    tapWhenEnabled(
      confirm.waitForExistence(timeout: 2)
        ? confirm : buttons.matching(identifier: "Erase this iPhone").firstMatch)
  }
}
