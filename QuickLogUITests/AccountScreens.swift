import XCTest

/// Only the whole way shows it: nobody can delete their account, the journal goes without being asked for, or private
/// entries stay after "erase journal".
extension QuickLogScreenshotTests {
  @MainActor
  func testDeleteAccount() throws {
    let app = try launchOnFreshSimulator(
      arguments: ["-qaJournal", UUID().uuidString, "--fake-account-signed-out"] + Self.english)
    logDiaper("wet", in: app)
    XCTAssertTrue(element("lastDiaper", in: app).waitForExistence(timeout: Self.busyTimeout))
    openSettings("settingsAccount", in: app)
    let signIn = element("accountSignIn", in: app)
    let page = app.scrollViews.firstMatch
    reach(signIn, in: page)
    try shoot(app, scroll: page, named: "account-light-signin")
    tapWhenEnabled(signIn)

    let delete = app.buttons["accountDelete"]
    XCTAssertTrue(delete.waitForExistence(timeout: Self.busyTimeout))
    reach(delete, in: page)
    tapWhenEnabled(delete)
    let erase = app.switches["eraseThisIPhone"]
    XCTAssertTrue(erase.waitForValue("0"), "Erasing the journal must be a choice")
    let sheet = app.scrollViews.containing(.switch, identifier: "eraseThisIPhone").firstMatch
    reach(erase, in: sheet)
    tapWhenEnabled(erase)
    XCTAssertTrue(erase.waitForValue("1"))
    try shoot(app, scroll: sheet, named: "account-light-delete-erase")
    tapWhenEnabled(app.buttons["confirmAccountDelete"])

    // The erased iPhone starts over at the introduction's first page.
    XCTAssertTrue(
      element("firstRunHeading", in: app).waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(signIn.waitForExistence(timeout: Self.busyTimeout), "Still signed in")
    XCTAssertFalse(delete.exists)
    app.leaveFirstRun()
    assertEmptyLog(in: app)
  }
}
