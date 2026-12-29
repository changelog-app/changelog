import XCTest

/// Pictures of Growth as the fifth log button (#839): Today, the Log buttons page, both at the largest text.
extension QuickLogScreenshotTests {
  @MainActor
  func testGrowthButton() throws {
    let app = try launchOnFreshSimulator(arguments: [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-01T09:00", "-qaGrowthFixture", "YES",
      "-qaCustomizeSuite", UUID().uuidString, "-qaInAppTimersOnly",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ])
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(app.buttons["logGrowth"].exists, "Growth is off until someone turns it on")
    try captureLogButtonsPage(app)
    try captureFiveButtons(app)
    relaunchAtAX5(app)
    try captureFiveButtonsAX5(app)
  }

  @MainActor
  private func captureLogButtonsPage(_ app: XCUIApplication) throws {
    let page = openLogButtons(in: app)
    let growth = app.switches["logButtonGrowth"]
    XCTAssertEqual(growth.value as? String, "0")
    try shoot(app, scroll: page, named: "growth-button-settings-off-light")
    tapWhenEnabled(growth)
    XCTAssertTrue(growth.waitForValue("1", timeout: Self.busyTimeout))
    try shoot(app, scroll: page, named: "growth-button-settings-light")
    tapWhenEnabled(app.navigationBars["Log buttons"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsDone"])
  }

  @MainActor
  private func captureFiveButtons(_ app: XCUIApplication) throws {
    let growth = app.buttons["logGrowth"]
    XCTAssertTrue(settled(growth, enabled: true))
    XCTAssertEqual(growth.label, "Log growth")
    XCTAssertGreaterThan(growth.frame.minY, app.buttons["logPump"].frame.midY)
    XCTAssertGreaterThan(growth.frame.width, app.buttons["logPump"].frame.width * 1.9)
    try shoot(app, named: "growth-button-today-light")

    growth.press(forDuration: 1)
    let drawer = app.navigationBars["Growth"]
    XCTAssertTrue(drawer.waitForExistence(timeout: Self.busyTimeout), "A hold acts like a tap")
    XCTAssertFalse(app.buttons["entrySave"].isEnabled, "Nothing is set yet")
    tapWhenEnabled(drawer.buttons["Cancel"])
    XCTAssertTrue(drawer.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(element("savedBanner", in: app).exists)
  }

  @MainActor
  private func captureFiveButtonsAX5(_ app: XCUIApplication) throws {
    let growth = app.buttons["logGrowth"]
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<6 where !(growth.exists && growth.frame.maxY < dockTop(app)) {
      drag(app.timelineList, from: 0.6, to: 0.4)
    }
    XCTAssertTrue(settled(growth, enabled: true))
    try shoot(app, named: "growth-button-today-ax5-light")
    app.showTop()
    let page = openLogButtons(in: app)
    try shoot(app, scroll: page, named: "growth-button-settings-ax5-light-1")
    let growthSwitch = app.switches["logButtonGrowth"]
    for _ in 0..<8 where !(growthSwitch.exists && growthSwitch.isHittable) {
      drag(page, from: 0.75, to: 0.3)
    }
    drag(page, from: 0.75, to: 0.3)
    try shoot(app, scroll: page, named: "growth-button-settings-ax5-light-2")
  }

  /// The page's scroll view.
  @MainActor
  private func openLogButtons(in app: XCUIApplication) -> XCUIElement {
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.scrollViews["settingsScroll"]
    let link = app.buttons["settingsLogButtons"]
    XCTAssertTrue(settings.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<10 where !(link.exists && link.isHittable) {
      drag(settings, from: 0.65, to: 0.35)
    }
    tapWhenEnabled(link)
    XCTAssertTrue(app.navigationBars["Log buttons"].waitForExistence(timeout: Self.busyTimeout))
    return app.scrollViews.containing(.switch, identifier: "logButtonBottle").firstMatch
  }
}
