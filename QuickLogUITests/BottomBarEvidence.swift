import XCTest
import notify

/// Pictures of the bottom bar (`docs/design/bottom-bar-addendum.md`), one panel for each state on the boards there.
/// Only the real bar shows it: a tab or + moves with the page, + is covered, or no feed can be stopped from Settings.
extension QuickLogScreenshotTests {
  private static let tabs = ["todayTab", "trendsTab", "settings"]

  @MainActor
  func testBottomBarMain() throws {
    let board = PanelBoard()
    let app = try launchBottomBar()
    stopNursing(in: app)
    waitForBannerToClear(app)
    let places = Self.tabs.map { app.buttons[$0].frame }
    let add = app.buttons["logAnything"].frame
    try board.add(app, in: self, "rest")
    drag(app.timelineList, from: 0.75, to: 0.25)
    XCTAssertTrue(app.buttons["logAnything"].isHittable)
    try board.add(app, in: self, "scrolled")

    let running = try launchBottomBar(["-qaRadialPreview", "YES"], now: "2030-01-15T15:00")
    XCTAssertEqual(Self.tabs.map { running.buttons[$0].frame }, places)
    try board.add(running, in: self, "nursing")
    running.buttons["stopNursing"].press(forDuration: 1)
    try board.add(running, in: self, "ring")

    let again = try launchBottomBar()
    stopNursing(in: again)
    waitForBannerToClear(again)
    tapWhenEnabled(again.buttons["trendsTab"])
    let measure = again.buttons["addMeasurement"]
    XCTAssertTrue(measure.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(Self.tabs.map { again.buttons[$0].frame }, places)
    XCTAssertEqual(measure.frame, add)
    try board.add(again, in: self, "Trends")
    tapWhenEnabled(measure)
    let drawer = again.navigationBars["Growth"]
    tapWhenEnabled(drawer.buttons["Cancel"])
    XCTAssertTrue(drawer.waitForNonExistence(timeout: Self.busyTimeout))

    openSettings(in: again)
    XCTAssertEqual(Self.tabs.map { again.buttons[$0].frame }, places)
    XCTAssertEqual(again.buttons["logAnything"].frame, add)
    try board.add(again, in: self, "Settings")
    openSettings("settingsLogButtons", in: again)
    let page = again.navigationBars["Log buttons"]
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(again.buttons["todayTab"])
    XCTAssertTrue(page.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(again.buttons["settings"])
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout), "Settings lost its page")

    let five = try launchBottomBar(Self.fiveButtons)
    openSettings(in: five)
    stopNursing(in: five)
    XCTAssertTrue(element("savedBanner", in: five).exists, "Settings doesn't say what was saved")
    try board.add(five, in: self, "message")
    tapWhenEnabled(five.buttons["todayTab"])
    waitForBannerToClear(five)
    XCTAssertTrue(element("recentLine", in: five).waitForExistence(timeout: Self.busyTimeout))
    try board.add(five, in: self, "five")
    try board.attach(to: self, named: "bottom-bar-main-light")
  }

  @MainActor
  func testBottomBarCases() throws {
    let board = PanelBoard()
    for extra in [[], Self.fiveButtons] {
      let small = try launchBottomBar(["-qaSmallPhone", "YES"] + extra)
      stopNursing(in: small)
      waitForBannerToClear(small)
      try board.add(small, in: self, "small")
    }
    let small = try launchBottomBar(
      ["-qaSmallPhone", "YES", "-qaFailSaves", "YES", "-qaTestDynamicType", "YES"],
      now: "2030-01-15T15:00")
    try board.add(small, in: self, "small nursing")
    try captureFailedStop(in: small, on: board)

    let empty = try launchOnFreshSimulator(
      arguments: ["-qaJournal", UUID().uuidString] + Self.english)
    XCTAssertTrue(empty.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(
      empty.staticTexts[XCUIApplication.emptyLog].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(empty.staticTexts["Last feed"].exists, "A band without a feed")
    XCTAssertFalse(
      element("recentLine", in: empty).waitForExistence(timeout: 2), "A line without entries")
    try board.add(empty, in: self, "empty")
    tapWhenEnabled(empty.buttons["logAnything"])
    XCTAssertTrue(empty.buttons["logPicker.note"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(empty, in: self, "Log")

    try captureNursingSettings(in: captureOfflineFeed(on: board), on: board)
    try board.attach(to: self, named: "bottom-bar-cases-light")
  }

  /// The next Stop in `app` fails. The page behind Settings says so at the largest text, with Retry and Discard.
  @MainActor
  func captureFailedStop(in app: XCUIApplication, on board: PanelBoard) throws {
    openSettings("settingsAccount", in: app)
    let page = app.navigationBars["Account"]
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout))
    notify_post("com.kivarsha.changelog.qa-text-size.accessibility5")
    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(settled(stop, enabled: true))
    tapWhenEnabled(stop)
    let retry = app.buttons["failureRetry"]
    XCTAssertTrue(retry.waitForExistence(timeout: Self.busyTimeout), "Nothing says Stop failed")
    try board.add(app, in: self, "failed Stop")
    let failures = app.scrollViews.containing(.button, identifier: "failureRetry").firstMatch
    for id in ["failureRetry", "failureDiscard"] { reach(app.buttons[id], in: failures) }
    try board.add(app, in: self, "Retry and Discard")
    XCTAssertTrue(page.exists, "Stop left the page")
    // The journal takes no Stop from 2030, so Retry can't succeed here.
    tapWhenEnabled(app.buttons["failureDiscard"])
    XCTAssertTrue(retry.waitForNonExistence(timeout: Self.busyTimeout), "Discard did nothing")
    XCTAssertTrue(stop.exists, "The feed is gone")
  }

  @MainActor
  func captureOfflineFeed(on board: PanelBoard) throws -> XCUIApplication {
    let app = try openCaregivers(
      role: "owner",
      extra: [
        "-qaSeedSharingPeer", "YES", "-qaSyncOutage", "YES", "-qaSyncOffline", "YES",
        "-qaTestDynamicType", "YES", "-qaInAppTimersOnly",
      ])
    for id in ["caregiverCreate", "caregiverSubmit"] { tapWhenEnabled(app.buttons[id]) }
    XCTAssertTrue(element("caregiverOwner", in: app).waitForExistence(timeout: Self.busyTimeout))
    goBack(from: "Caregivers", in: app)
    closeSettings(in: app)
    logDiaper("wet", in: app)
    let offline = app.buttons["offlineSync"]
    XCTAssertTrue(offline.waitForExistence(timeout: Self.busyTimeout), "Nothing says offline")
    waitForBannerToClear(app)
    try board.add(app, in: self, "offline")

    startNursing("Left", in: app)
    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(stop.waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "message")
    waitForBannerToClear(app)
    notify_post("com.kivarsha.changelog.qa-text-size.accessibility5")
    let change = app.buttons["switchSide"]
    XCTAssertTrue(settled(change, enabled: true))
    for control in [offline, stop, change, app.buttons["logAnything"]] {
      XCTAssertTrue(control.isHittable, "\(control) is covered")
    }
    XCTAssertGreaterThan(change.frame.minY, stop.frame.maxY)
    tapWhenEnabled(app.buttons["todayTab"])
    let feed = app.buttons["runningFeed"]
    XCTAssertTrue(feed.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    try board.add(app, in: self, "largest text")
    notify_post("com.kivarsha.changelog.qa-text-size.large")
    return app
  }

  @MainActor
  private func captureNursingSettings(in app: XCUIApplication, on board: PanelBoard) throws {
    let stop = app.buttons["stopNursing"]
    openSettings(in: app)
    XCTAssertTrue(settled(stop, enabled: true))
    try board.add(app, in: self, "Settings nursing")
    openSettings("settingsAccount", in: app)
    XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(stop, enabled: true))
    try board.add(app, in: self, "Account nursing")
    stopNursing(in: app)
    XCTAssertTrue(app.navigationBars["Account"].exists, "Stop left the page")
  }

  private static var fiveButtons: [String] {
    let buttons = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(buttons.utf8).map { String(format: "%02x", $0) }.joined()
    return ["-quickLogButtons", "<\(stored)>"]
  }

  /// A feed runs. The timer follows the later of both clocks, and the journal takes no Stop from the future.
  @MainActor
  private func launchBottomBar(
    _ extra: [String] = [], now: String = "2026-12-15T15:00"
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaDayLineFixture", "YES",
        "-qaRadialClock", "YES", "-qaInAppTimersOnly",
      ] + Self.english + extra)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }
}
