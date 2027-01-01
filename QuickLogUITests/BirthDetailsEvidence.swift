import XCTest

/// Only the whole way shows it: the question before birth date and sex leave this iPhone can't be read or answered, or
/// a drawer hides its buttons. Takes the idea's pictures.
extension QuickLogScreenshotTests {
  @MainActor
  func testBirthDetails() throws {
    let board = PanelBoard()
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-11-06T11:53", "-qaCaregivers", "owner",
        "--fake-account-signed-in",
      ] + Self.english)
    showBand(in: app)
    try board.add(app, in: self, "settings-empty-light")
    tapWhenEnabled(app.buttons["birthDetails-birthDate"])
    app.pickerWheels.element(boundBy: 0).adjust(toPickerWheelValue: "August")
    tapWhenEnabled(app.buttons["birthDetailDone"])
    XCTAssertTrue(shows("Aug 6, 2026", for: "birthDate", in: app))
    try board.add(app, in: self, "settings-one-light")
    tapWhenEnabled(app.buttons["birthDetails-sex"])
    tapWhenEnabled(app.buttons["sex-female"])
    tapWhenEnabled(app.buttons["birthDetailDone"])
    XCTAssertTrue(shows("Female", for: "sex", in: app))

    openSettings("settingsCaregivers", in: app)
    tapWhenEnabled(app.buttons["caregiverCreate"])
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    reach(app.buttons["birthDetailsCancel"], in: app.scrollViews.element(boundBy: 0))
    try board.add(app, in: self, "create-light")
    tapWhenEnabled(app.buttons["birthDetailsInclude"])
    XCTAssertTrue(
      element("caregiverMemberSelf", in: app).waitForExistence(timeout: Self.busyTimeout))
    goBack(from: "Caregivers", in: app)
    showBand(in: app)
    XCTAssertTrue(
      element("birthDetailsShared", in: app).waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "settings-shared-light")
    try addDrawers(of: app, to: board)
    app.terminate()

    for (name, log) in [("add", []), ("add-existing", ["-qaLogDetails", "both"])] {
      let joining = try openAddQuestion(log: log)
      try board.add(joining, in: self, "\(name)-light")
      joining.terminate()
    }
    try board.attach(to: self, named: "birth-details-setup-light")
  }

  /// Where the details show besides Settings and sharing, and the largest text.
  @MainActor
  func testBirthDetailsExtras() throws {
    let board = PanelBoard()
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-11-06T11:53",
        "-qaBackupFixture", "YES", "-qaLogDetails", "both",
      ] + Self.english)
    logDiaper("dirty", in: app)
    openSettings("settingsExport", in: app)
    XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "export-light")
    tapWhenEnabled(app.buttons["backupCancel"])
    openSettings("settingsRestore", in: app)
    XCTAssertTrue(
      element("backupBirthDetails", in: app).waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "restore-light")
    tapWhenEnabled(app.buttons["backupConfirm"])
    let result = element("backupResult", in: app)
    XCTAssertTrue(result.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(result.label.contains("Restored birth date and sex."), result.label)
    try board.add(app, in: self, "restored-light")
    goBack(from: "Restore backup", in: app)
    let credit = element("growthStandardsCredit", in: app)
    let settings = app.scrollViews["settingsScroll"]
    for _ in 0..<12 where !app.canTap(credit) { settings.swipeUp() }
    settings.swipeUp()
    try board.add(app, in: self, "about-light")

    relaunchAtAX5(app)
    openSettings(in: app)
    reach(app.buttons["birthDetails-sex"], in: app.scrollViews["settingsScroll"])
    try board.add(app, in: self, "settings-large-light")
    tapWhenEnabled(app.buttons["birthDetails-sex"])
    XCTAssertTrue(app.buttons["sex-male"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "sex-large-light")
    try board.attach(to: self, named: "birth-details-extras-light")
  }

  @MainActor
  private func addDrawers(of app: XCUIApplication, to board: PanelBoard) throws {
    tapWhenEnabled(app.buttons["birthDetails-sex"])
    XCTAssertTrue(app.buttons["sex-male"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "sex-light")
    tapWhenEnabled(app.buttons["birthDetailDone"])
    tapWhenEnabled(app.buttons["birthDetails-birthDate"])
    let remove = app.buttons["birthDetailRemove"]
    XCTAssertTrue(remove.waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "date-light")
    // The question closes when light and dark change under it.
    let confirm = app.buttons["birthDetailConfirmRemoval"]
    try board.add(app, in: self, "remove-light") { mode in
      show(mode)
      _ = confirm.waitForNonExistence(timeout: 3)
      if !confirm.exists { tapWhenEnabled(remove) }
      XCTAssertTrue(confirm.waitForExistence(timeout: Self.busyTimeout))
    }
  }

  @MainActor
  private func openAddQuestion(log: [String]) throws -> XCUIApplication {
    let app = try openCaregivers(
      role: "join",
      extra: [
        "-qaNow", "2026-11-06T11:53", "-qaPercentiles", "three", "-qaCamera", "explain",
      ] + log)
    for id in ["caregiverJoin", "caregiverCameraContinue", "caregiverFakeScan"] {
      tapWhenEnabled(app.buttons[id])
    }
    for id in ["caregiverSubmit", "caregiverAdd"] {
      XCTAssertTrue(app.buttons[id].waitForExistence(timeout: Self.busyTimeout), id)
      tapWhenEnabled(app.buttons[id])
    }
    XCTAssertTrue(
      element("birthDetailsQuestion", in: app).waitForExistence(timeout: Self.busyTimeout))
    return app
  }

  @MainActor
  private func showBand(in app: XCUIApplication) {
    openSettings(in: app)
    reach(app.buttons["birthDetails-sex"], in: app.scrollViews["settingsScroll"])
    let birthDate = app.buttons["birthDetails-birthDate"]
    for _ in 0..<6 where !app.canTap(birthDate) {
      drag(app.scrollViews["settingsScroll"], from: 0.4, to: 0.6)
    }
    XCTAssertTrue(birthDate.isHittable)
  }

  @MainActor
  private func shows(_ value: String, for id: String, in app: XCUIApplication) -> Bool {
    let row = app.buttons["birthDetails-\(id)"]
    let text = NSPredicate { _, _ in "\(row.label) \(row.value ?? "")".contains(value) }
    return XCTWaiter.wait(
      for: [XCTNSPredicateExpectation(predicate: text, object: nil)], timeout: Self.busyTimeout)
      == .completed
  }
}
