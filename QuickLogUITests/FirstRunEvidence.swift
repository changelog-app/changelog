import UIKit
import XCTest

/// Takes the idea's pictures: the introduction from its first page to Today, and every place it changed.
extension QuickLogScreenshotTests {
  @MainActor
  func testFirstRun() throws {
    try captureStory()
    try captureWelcome()
    try captureSettingsAndErase()
    try captureSizes()
  }

  /// The nine panels of the approved board. Each relaunch must come back to the page it left.
  @MainActor
  private func captureStory() throws {
    let story = PanelBoard()
    let drawer = PanelBoard()
    let app = try launchFirstRun(["--fake-account-signed-out", "-qaFirstRunDemo", "slide"])
    tapWhenEnabled(app.buttons["firstRunNext"])
    waitForPage("Log with one hand", in: app)
    pause(2.5)  // The demonstration starts by itself and stands still.
    try add(app, page: "Log with one hand", to: story)
    app.terminate()
    // Without the test's own unit the choices on the units page show.
    let unit = try XCTUnwrap(app.launchArguments.firstIndex(of: "-bottleVolumeUnit"))
    app.launchArguments.removeSubrange(unit...unit + 1)
    app.launchArguments = app.launchArguments.map { $0 == "slide" ? "hold" : $0 }
    app.launch()
    waitForPage("Keep holding Bottle", in: app)
    pause(1)
    try add(app, page: "Keep holding Bottle", to: story)
    let bottle = element("practiceBottle", in: app)
    bottle.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).press(
      forDuration: 1,
      thenDragTo: bottle.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: -0.9)))
    try add(app, page: "You chose 120 mL", to: story)
    bottle.tap()
    XCTAssertTrue(app.buttons["saveBottle"].waitForExistence(timeout: Self.busyTimeout))
    try drawer.add(app, in: self, "drawer-light")
    tapWhenEnabled(app.buttons["saveBottle"])
    try add(app, page: "You chose 120 mL", to: drawer)
    try drawer.attach(to: self, named: "first-run-drawer-light")

    tapWhenEnabled(app.buttons["firstRunNext"])
    try add(app, page: "One day, one shared log", to: story)
    tapWhenEnabled(app.buttons["firstRunNext"])
    try add(app, page: "When’s the next feed?", to: story)
    tapWhenEnabled(app.buttons["firstRunNext"])
    try add(app, page: "How would you like to begin?", to: story)
    tapWhenEnabled(app.buttons["firstRunStart"])
    try add(app, page: "How do you measure a bottle?", to: story)
    tapWhenEnabled(app.buttons["firstRunBottle-fluidOunces"])
    try shoot(app, named: "first-run-units-light")
    relaunchUnitsInUS(app)
    try add(app, page: "How do you measure a bottle?", to: story)
    tapWhenEnabled(app.buttons["firstRunNext"])
    try add(app, page: "Want to see percentiles?", to: story)
    try story.attach(to: self, named: "first-run-story-light")
    tapWhenEnabled(app.buttons["firstRunNext"])
    assertEmptyLog(in: app)
    app.terminate()
  }

  /// The units page as an iPhone from the US presets it: Skip takes the region's units, Back shows them.
  @MainActor
  private func relaunchUnitsInUS(_ app: XCUIApplication) {
    app.terminate()
    app.launchArguments += ["-qaFirstRunUS", "YES"]
    app.launch()
    waitForPage("How do you measure a bottle?", in: app)
    tapWhenEnabled(app.buttons["firstRunSkip"])
    waitForPage("Want to see percentiles?", in: app)
    tapWhenEnabled(app.buttons["firstRunBack"])
    waitForPage("How do you measure a bottle?", in: app)
    XCTAssertTrue(app.buttons["firstRunBottle-fluidOunces"].isSelected)
    XCTAssertTrue(app.buttons["firstRunGrowth-imperial"].isSelected)
    XCTAssertTrue(
      element("firstRunUnitsNote", in: app).label.hasPrefix("We picked these units"))
  }

  @MainActor
  private func captureWelcome() throws {
    let states = try launchFirstRun(["-qaWidgetAppearance", "light", "-qaFirstRunBoard", "YES"])
    XCTAssertTrue(
      element("qaFirstRunBoard", in: states).waitForExistence(timeout: Self.busyTimeout))
    try shoot(states, named: "first-run-welcome-light")
    states.terminate()

    let board = PanelBoard()
    let app = try launchFirstRun([
      "--fake-account-signed-out", "--fake-account-sign-in-failure", "-qaBackupFixture", "YES",
    ])
    try add(app, page: "Welcome to Changelog", to: board)
    tapWhenEnabled(app.buttons["accountSignIn"])
    XCTAssertTrue(
      element("firstRunMessage", in: app).waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "failed-light")
    let restored = PanelBoard()
    try captureBringing(app, restores: true, on: restored)

    let joining = try launchFirstRun(["--fake-account-signed-out", "-qaCaregivers", "join"])
    tapWhenEnabled(joining.buttons["accountSignIn"])
    waitForPage("Log with one hand", in: joining)
    tapWhenEnabled(joining.buttons["firstRunBack"])
    XCTAssertTrue(
      element("firstRunSignedIn", in: joining).waitForExistence(timeout: Self.busyTimeout))
    try board.add(joining, in: self, "signed-in-light")
    try board.attach(to: self, named: "first-run-account-light")
    try captureJoin(joining)

    let importing = try launchFirstRun([
      "--fake-account-signed-out", "-qaImportFixture", "YES",
    ])
    try captureBringing(importing, restores: false, on: restored)
    try restored.attach(to: self, named: "first-run-bring-done-light")

    let offer = try launchFirstRun(["-qaLogReturn", "offer", "--fake-account-signed-in"])
    XCTAssertTrue(offer.buttons["logReturnUse"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(offer, named: "first-run-offer-light")
    offer.terminate()
  }

  @MainActor
  private func captureJoin(_ app: XCUIApplication) throws {
    let board = PanelBoard()
    tapWhenEnabled(app.buttons["firstRunNext"])
    waitForPage("Log with one hand", in: app)
    tapWhenEnabled(app.buttons["firstRunSkip"])
    tapWhenEnabled(app.buttons["firstRunJoin"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    XCTAssertTrue(app.buttons["caregiverSubmit"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "name-light")
    tapWhenEnabled(app.buttons["caregiverSubmit"])
    XCTAssertTrue(app.buttons["caregiverAdd"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "history-light")
    try board.attach(to: self, named: "first-run-join-light")
    tapWhenEnabled(app.buttons["caregiverAdd"])
    waitForPage("You joined the shared log", in: app)
    try shoot(app, named: "first-run-joined-light")
    app.terminate()
  }

  /// After an import or a restore the pages go on without a way to undo it.
  @MainActor
  private func captureBringing(
    _ app: XCUIApplication, restores: Bool, on board: PanelBoard
  ) throws {
    tapWhenEnabled(app.buttons["firstRunNext"])
    waitForPage("Log with one hand", in: app)
    tapWhenEnabled(app.buttons["firstRunSkip"])
    tapWhenEnabled(app.buttons["firstRunBring"])
    waitForPage("Where is your log?", in: app)
    if !restores { try shoot(app, named: "first-run-bring-light") }
    tapWhenEnabled(app.buttons[restores ? "firstRunRestore" : "huckleberryImport"])
    let confirm = app.buttons[restores ? "backupConfirm" : "huckleberryConfirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: Self.busyTimeout))
    if restores { try board.add(app, in: self, "restore-light") }
    tapWhenEnabled(confirm)
    try add(
      app, page: restores ? "You restored your backup" : "You imported your entries", to: board)
    app.terminate()
  }

  @MainActor
  private func captureSettingsAndErase() throws {
    let board = PanelBoard()
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "--fake-account-signed-in", "--fake-account-erase-unconfirmed",
      ] + Self.english)
    logDiaper("wet", in: app)
    openSettings(in: app)
    let row = app.buttons["showIntroduction"]
    reach(row, in: app.scrollViews["settingsScroll"])
    try board.add(app, in: self, "row-light")
    tapWhenEnabled(row)
    try add(app, page: "Welcome to Changelog", to: board)
    for page in ["Log with one hand", "One day, one shared log", "When’s the next feed?"] {
      tapWhenEnabled(app.buttons["firstRunNext"])
      waitForPage(page, in: app)
    }
    try board.add(app, in: self, "last-light")
    try board.attach(to: self, named: "first-run-replay-light")
    tapWhenEnabled(app.buttons["firstRunNext"])
    XCTAssertTrue(settled(row), "The replay must end at its row")

    let erase = app.buttons["erase-phone"]
    for _ in 0..<8 where !app.canTap(erase) {
      drag(app.scrollViews["settingsScroll"], from: 0.4, to: 0.7)
    }
    tapWhenEnabled(erase)
    confirmErase(in: app)
    waitForPage("Before you start again", in: app)
    try shoot(app, named: "first-run-warning-light")
    tapWhenEnabled(app.buttons["firstRunNext"])
    waitForPage("Welcome to Changelog", in: app)
    XCTAssertTrue(
      app.buttons["accountSignIn"].waitForExistence(timeout: Self.busyTimeout), "Still signed in")
    app.terminate()
  }

  @MainActor
  private func captureSizes() throws {
    let small = try launchFirstRun(["--fake-account-signed-out", "-qaSmallPhone", "YES"])
    waitForPage("Welcome to Changelog", in: small)
    try shoot(small, named: "first-run-small-light")
    small.terminate()

    let app = try launchFirstRun([
      "--fake-account-signed-out",
      Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ])
    tapWhenEnabled(app.buttons["firstRunNext"])
    waitForPage("Log with one hand", in: app)
    tapWhenEnabled(app.buttons["firstRunSkip"])
    waitForPage("How would you like to begin?", in: app)
    reach(app.buttons["firstRunStart"], in: app.scrollViews["firstRunBody"])
    tapWhenEnabled(app.buttons["firstRunStart"])
    waitForPage("How do you measure a bottle?", in: app)
    try shoot(app, named: "first-run-ax5-light")
    app.terminate()
  }

  @MainActor
  private func launchFirstRun(_ arguments: [String]) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaFirstRun", "YES",
      ] + Self.english + arguments)
  }

  @MainActor
  private func waitForPage(_ title: String, in app: XCUIApplication) {
    let heading = app.descendants(matching: .any).matching(identifier: "firstRunHeading")
      .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: Self.busyTimeout), "No page \(title)")
  }

  @MainActor
  private func add(
    _ app: XCUIApplication, page title: String, to board: PanelBoard
  ) throws {
    waitForPage(title, in: app)
    try board.add(app, in: self, "\(title)-light")
  }
}
