import XCTest

/// Takes the idea's pictures: Create, Add and the introduction go straight on with a saved birth date or sex, and
/// Settings says afterwards who sees them.
extension QuickLogScreenshotTests {
  @MainActor
  func testBirthDetailsSharing() throws {
    let creating = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCaregivers", "owner", "--fake-account-signed-in",
      ] + Self.english)
    chooseFemale(in: creating)
    openCaregiversAgain(in: creating)
    tapWhenEnabled(creating.buttons["caregiverCreate"])
    let submit = creating.buttons["caregiverSubmit"]
    reach(submit, in: creating.scrollViews.firstMatch)
    try shoot(creating, named: "birth-sharing-create-light")
    tapWhenEnabled(submit)
    try expectMember(in: creating, named: "birth-sharing-created-light")
    try expectSharedSex(in: creating, named: "birth-sharing-created-settings-light")
    creating.terminate()

    let adding = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCaregivers", "join", "--fake-account-signed-in",
      ] + Self.english)
    chooseFemale(in: adding)
    openCaregiversAgain(in: adding)
    for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
      tapWhenEnabled(adding.buttons[id])
    }
    let add = adding.buttons["caregiverAdd"]
    XCTAssertTrue(add.waitForExistence(timeout: Self.busyTimeout))
    try shoot(adding, named: "birth-sharing-add-light")
    tapWhenEnabled(add)
    try expectMember(in: adding, named: "birth-sharing-added-light")
    try expectSharedSex(in: adding, named: "birth-sharing-added-settings-light")
    adding.terminate()

    try shootIntroduction()
  }

  @MainActor
  private func shootIntroduction() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaFirstRun", "YES", "--fake-account-signed-out", "-qaCaregivers", "join",
      ] + Self.english)
    for id in [
      "accountSignIn", "firstRunSkip", "firstRunJoin", "caregiverFakeScan", "caregiverSubmit",
      "caregiverAdd", "firstRunNext", "firstRunSkip", "firstRunDetail-sex", "sex-female",
      "birthDetailDone",
    ] {
      tapWhenEnabled(app.buttons[id])
    }
    XCTAssertTrue(
      element("firstRunShared", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "birth-sharing-introduction-light")
    tapWhenEnabled(app.buttons["firstRunNext"])
    XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(app.alerts.firstMatch.exists)
    try shoot(app, named: "birth-sharing-today-light")
    openSettings(in: app)
    reach(app.buttons["birthDetails-sex"], in: app.scrollViews["settingsScroll"])
    XCTAssertEqual(app.buttons["birthDetails-sex"].value as? String, "Female")
    app.terminate()
  }

  @MainActor
  private func chooseFemale(in app: XCUIApplication) {
    openSettings("birthDetails-sex", in: app)
    tapWhenEnabled(app.buttons["sex-female"])
    tapWhenEnabled(app.buttons["birthDetailDone"])
  }

  @MainActor
  private func openCaregiversAgain(in app: XCUIApplication) {
    app.scrollViews["settingsScroll"].swipeDown()
    openSettings("settingsCaregivers", in: app)
  }

  @MainActor
  private func expectMember(in app: XCUIApplication, named name: String) throws {
    XCTAssertTrue(
      element("caregiverMemberSelf", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: name)
  }

  @MainActor
  private func expectSharedSex(in app: XCUIApplication, named name: String) throws {
    goBack(from: "Caregivers", in: app)
    reach(app.buttons["birthDetails-sex"], in: app.scrollViews["settingsScroll"])
    XCTAssertTrue(
      element("birthDetailsShared", in: app).waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(app.buttons["birthDetails-sex"].value as? String, "Female")
    try shoot(app, named: name)
  }
}
