import XCTest

/// Only the whole way shows it: a backup, a restore or an import reports success and entries are missing, or the button
/// that saves them can't be reached.
extension QuickLogScreenshotTests {
  @MainActor
  func testBackup() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaBackupFixture", "YES", "-qaImportFixture", "YES",
        "-qaCompleteBackupShare", "YES", "-growthUnits", "metric",
      ] + Self.english)
    logDiaper("dirty", in: app)
    XCTAssertTrue(element("lastDiaper", in: app).waitForExistence(timeout: Self.busyTimeout))

    // One entry here, two in the file, two more in the import.
    openSettings("settingsExport", in: app)
    try run("backupShare", counting: "1", as: "backup-light-export", in: app)
    tapWhenEnabled(app.buttons["backupDone"])
    openSettings("settingsRestore", in: app)
    try run("backupConfirm", counting: "2", as: "backup-light-restore", in: app)
    goBack(from: "Restore backup", in: app)

    openSettings("huckleberryImport", in: app)
    let count = element("huckleberryCount", in: app)
    XCTAssertTrue(count.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(count.label.hasPrefix("2 "), count.label)
    let confirm = app.buttons["huckleberryConfirm"]
    let page = app.scrollViews.containing(.button, identifier: "huckleberryConfirm").firstMatch
    reach(confirm, in: page)
    try shoot(app, scroll: page, named: "backup-light-huckleberry")
    tapWhenEnabled(confirm)
    tapWhenEnabled(app.buttons["backupDone"])
    closeSettings(in: app)

    waitForBannerToClear(app)
    app.showEntries()
    for text in [
      "Diaper, dirty", "Diaper, mixed", "Sample import note", "Sample journal note", "Diaper, wet",
    ] {
      assertOneRow(text, in: app)
    }
  }

  @MainActor
  private func run(
    _ id: String, counting events: String, as name: String, in app: XCUIApplication
  ) throws {
    let count = element("backupCount", in: app)
    XCTAssertTrue(count.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(count.label.hasPrefix("\(events) "), count.label)
    let page = app.scrollViews.containing(.staticText, identifier: "backupCount").firstMatch
    let action = app.buttons[id]
    reach(action, in: page)
    try shoot(app, scroll: page, named: name)
    tapWhenEnabled(action)
    XCTAssertTrue(action.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(element("backupResult", in: app).waitForExistence(timeout: Self.busyTimeout))
  }
}
