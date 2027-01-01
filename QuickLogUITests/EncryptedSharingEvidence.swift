import XCTest
import notify

/// Takes the pictures of encrypted sharing: what the switch says, the codes, a missing or lost key, saves this iPhone
/// can't read, and the questions before sharing ends.
extension QuickLogScreenshotTests {
  @MainActor
  func testEncryptedSharing() throws {
    try shootSwitch()
    try shootOwner()
    try shootLostKey()
    try shootPartner()
    try shootMissingKey()
  }

  @MainActor
  private func shootSwitch() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCaregivers", "owner", "--fake-account-signed-in",
        "-qaSwitch", "YES",
      ] + Self.english)
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: Self.busyTimeout))
    // An open alert keeps its colors, so each mode starts the app. It asks until someone taps OK.
    let start: (Palette) -> Void = { mode in
      app.terminate()
      app.launchArguments += ["-qaAppearanceHour", mode == .dark ? "23" : "12"]
      app.launch()
      XCTAssertTrue(alert.waitForExistence(timeout: Self.busyTimeout))
    }
    try shoot(
      app, scroll: alert, named: "encrypted-switch-light",
      enter: { if $0 == .dark { start($0) } })
    start(.light)
    tapWhenEnabled(alert.buttons["OK"])
    openSettings("birthDetails-sex", in: app)
    tapWhenEnabled(app.buttons["sex-female"])
    tapWhenEnabled(app.buttons["birthDetailDone"])
    let settings = app.scrollViews["settingsScroll"]
    settings.swipeDown()
    openSettings("settingsCaregivers", in: app)
    XCTAssertTrue(
      element("caregiverSwitch", in: app).waitForExistence(timeout: Self.busyTimeout))
    let page = app.scrollViews.firstMatch
    try shoot(app, scroll: page, named: "encrypted-switch-stays-light")
    tapWhenEnabled(app.buttons["caregiverCreate"])
    try shoot(app, scroll: page, named: "encrypted-create-light")
    reach(app.buttons["caregiverSubmit"], in: page)
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    reach(app.buttons["birthDetailsCancel"], in: page)
    try shoot(app, scroll: page, named: "encrypted-birth-light")
    app.terminate()
  }

  @MainActor
  private func shootOwner() throws {
    let app = try openCaregivers(
      role: "owner", extra: ["-qaStoredBox", "damaged", "-qaHoldPeer", "YES"])
    let page = app.scrollViews.firstMatch
    createLog(in: app)
    reach(app.buttons["caregiverInvite"], in: page)
    tapWhenEnabled(app.buttons["caregiverInvite"])
    reach(app.buttons["caregiverShowCode"], in: page)
    try shoot(app, scroll: page, named: "encrypted-warning-light")
    tapWhenEnabled(app.buttons["caregiverShowCode"])
    reach(app.buttons["caregiverNewCode"], in: page)
    drag(page, from: 0.6, to: 0.4)
    try shoot(app, scroll: page, named: "encrypted-code-light")
    notify_post("com.kivarsha.changelog.qa-peer-join")

    let remove = app.buttons["caregiverRemove"]
    XCTAssertTrue(remove.waitForExistence(timeout: Self.busyTimeout), "Nobody joined")
    let end = app.buttons["caregiverEnd sharing"]
    let alert = app.alerts.firstMatch
    // An open alert keeps its colors, so each mode opens its own.
    let openEnd: (Palette) throws -> Void = { [self] mode in
      if alert.exists { tapWhenEnabled(alert.buttons["Cancel"]) }
      show(mode)
      reach(end, in: page)
      tapWhenEnabled(end)
      XCTAssertTrue(alert.waitForExistence(timeout: Self.busyTimeout))
    }
    try shoot(app, scroll: alert, named: "encrypted-end-light", enter: openEnd)
    tapWhenEnabled(alert.buttons["Cancel"])

    reach(remove, in: page)
    tapWhenEnabled(remove)
    tapWhenEnabled(alert.buttons["Remove"])
    XCTAssertTrue(remove.waitForNonExistence(timeout: Self.busyTimeout), "The partner stayed")
    try shoot(app, scroll: page, named: "encrypted-removed-light")

    try shootOwnerSettings(in: app)
    app.terminate()
  }

  @MainActor
  private func shootOwnerSettings(in app: XCUIApplication) throws {
    goBack(from: "Caregivers", in: app)
    let settings = app.scrollViews["settingsScroll"]
    reach(app.buttons["birthDetails-sex"], in: settings)
    try shoot(app, scroll: settings, named: "encrypted-unreadable-light")
    tapWhenEnabled(app.switches["settingsSyncSwitch"])
    XCTAssertTrue(
      app.buttons["confirmEndSharing"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "encrypted-end-sheet-light")
  }

  @MainActor
  private func shootLostKey() throws {
    let app = try openCaregivers(role: "owner", extra: ["-qaKeyLost", "YES"])
    createLog(in: app)
    let scan = app.buttons["caregiverScanKey"]
    XCTAssertTrue(scan.waitForExistence(timeout: Self.busyTimeout))
    reach(scan, in: app.scrollViews.firstMatch)
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "encrypted-key-lost-light")
    tapWhenEnabled(scan)
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    XCTAssertTrue(
      app.staticTexts["The key is on this iPhone."].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "encrypted-key-back-light")
    app.terminate()
  }

  /// An old code and a wrong one, from the open scanner. Leaves it open for the right one.
  @MainActor
  private func shootBadCodes(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    try shootBadCode("That iPhone has an older version", named: "encrypted-old-code-light", in: app)
    tapWhenEnabled(app.buttons["caregiverScanAgain"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    try shootBadCode("This code doesn’t fit", named: "encrypted-wrong-code-light", in: app)
    tapWhenEnabled(app.buttons["caregiverScanAgain"])
  }

  @MainActor
  private func shootBadCode(_ text: String, named name: String, in app: XCUIApplication) throws {
    let message = app.descendants(matching: .any).matching(identifier: "caregiverError")
      .matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: Self.busyTimeout), "Nothing says: \(text)")
    try shoot(app, scroll: app.scrollViews.firstMatch, named: name)
  }

  @MainActor
  private func shootPartner() throws {
    let app = try openCaregivers(
      role: "join", extra: ["-qaStoredBox", "newer", "-qaInvalidScan", "old"])
    let page = app.scrollViews.firstMatch
    tapWhenEnabled(app.buttons["caregiverJoin"])
    try shootBadCodes(in: app)
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    reach(app.buttons["caregiverSubmit"], in: page)
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    tapWhenEnabled(app.buttons["caregiverAdd"])
    XCTAssertTrue(
      element("caregiverNeedsUpdate", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: page, named: "encrypted-update-light")
    app.terminate()
  }

  @MainActor
  private func shootMissingKey() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaLogReturn", "locked", "--fake-account-signed-in",
      ] + Self.english)
    openSettings("settingsCaregivers", in: app)
    XCTAssertTrue(app.buttons["logReturnScan"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "encrypted-key-missing-light")
    app.terminate()
  }

  @MainActor
  private func createLog(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["caregiverCreate"])
    reach(app.buttons["caregiverSubmit"], in: app.scrollViews.firstMatch)
    tapWhenEnabled(app.buttons["caregiverSubmit"])
  }
}
