import XCTest

extension QuickLogScreenshotTests {
  // Per-area capture tests (coordinator 2026-12-19, owner test-time plan step 3): one area per test, so a PR round can
  // run only the areas its paths touch. Each seeded area starts from the shared synthetic journal.
  @MainActor
  func testTodayLight() throws {
    // Seed-time save confirmations (#451) come from this area only: one set per mode.
    var confirmations: [XCTAttachment] = []
    let app = try launchWithSyntheticJournal(.light) { confirmations.append($0) }
    let feed = element("runningFeed", in: app)
    let standard = try baselineMeasurements(app)
    let light = try captureJournal(app, named: "quick-log-light", palette: .light)

    relaunchAtAX5(app)
    XCTAssertTrue(feed.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(feed.frame.height, standard.feedHeight)
    let stop = app.buttons["stopNursing"]
    assertPinned(app, "stopNursing", "switchSide")
    let axNursing = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-nursing", palette: .light,
      pinnedTray: true)
    XCTAssertGreaterThan(app.buttons["logBottle"].frame.width, standard.buttonWidth)
    let accessibility = try captureJournal(
      app, named: "quick-log-ax", palette: .light, pinnedControl: stop)
    logMixedDiaper(app)
    // At AX5 the save banner occupies a row above Pump. Its dismissal moves the tap target.
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 10))
    startAXPump(app)
    try assertTodayBottom(app, rows: ["lastBottle", "lastDiaper"], showsEstimate: false)
    let axBoth = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-both-bottom", palette: .light)
    try assertAXSwitchLabels(app, palette: .light)
    stopAXPump(app)
    let axEstimate = try captureEstimate(
      app, named: "quick-log-ax-\(accessibility.count + 1)", palette: .light, accessibility: true)

    app.terminate()
    app.launchArguments.removeLast(2)
    app.launch()
    let lightEstimate = try captureEstimate(
      app, named: "quick-log-light-\(light.count + 1)", palette: .light)
    // Failed attempts must not leave named screenshots that collide with the retry.
    let shots = confirmations + light + [lightEstimate]
    (shots + accessibility + [axEstimate, axNursing, axBoth]).forEach(add)
  }

  @MainActor
  func testTimelineLight() throws {
    let app = try launchWithSyntheticJournal(.light)
    exerciseCorrections(app)
    let entries = try captureEntries(app, mode: "light", palette: .light)
    relaunchAtAX5(app)
    XCTAssertTrue(element("runningFeed", in: app).waitForExistence(timeout: 10))
    let axShots = try captureEntries(app, mode: "ax", palette: .light)
    (entries + axShots).forEach(add)
  }

  @MainActor
  func testTimersLight() throws {
    try timers(.light, mode: "light").forEach(add)
  }

  @MainActor
  func testPracticeLight() throws {
    let app = XCUIApplication()
    let shots = try capturePractice(app, mode: "light", palette: .light)
    let axShots = try capturePractice(app, mode: "ax", palette: .light)
    (shots + axShots).forEach(add)
  }

  @MainActor
  func testFailedSaveLight() throws {
    add(try captureFailedSave(.light))
  }

  @MainActor
  func testSettingsLight() throws {
    try captureSettings(.light)
    let account = try captureAccount(.light)
    let axShots = try captureAccount(.light, accessibility: true)
    (account + axShots).forEach(add)
  }

  @MainActor
  func testDayLineLight() throws {
    let shot = try captureDayLineNearHour(.light)
    let ax5 = try captureDayLineNearHour(.light, ax5: true)
    [shot, ax5].forEach(add)
  }

  @MainActor
  func testLogSheetsLight() throws {
    let shots = try captureLogSheets(.light)
    let axShots = try captureLogSheets(.light, ax5: true)
    (shots + axShots).forEach(add)
  }

  /// Seeded journal with nursing stopped first: the timer tour starts idle (it followed the estimate's stop).
  @MainActor
  private func timers(_ palette: Palette, mode: String) throws -> [XCTAttachment] {
    let app = try launchWithSyntheticJournal(palette)
    let stop = app.buttons["stopNursing"]
    waitForBannerToClear(app)
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    app.terminate()
    app.launch()
    return try exerciseConcurrentTimers(app, mode: mode, palette: palette)
  }

  @MainActor
  func testTodayNight() throws {
    var confirmations: [XCTAttachment] = []
    let app = try launchWithSyntheticJournal(.night) { confirmations.append($0) }
    let pages = try captureJournal(app, named: "quick-log-night", palette: .night)
    try assertNightTab("Timeline", in: app)
    app.tabBars.buttons["Timeline"].tap()
    try assertNightTab("Today", in: app)
    app.tabBars.buttons["Today"].tap()
    let estimate = try captureEstimate(
      app, named: "quick-log-night-\(pages.count + 1)", palette: .night)
    (confirmations + pages + [estimate]).forEach(add)
  }

  @MainActor
  func testTimelineNight() throws {
    let app = try launchWithSyntheticJournal(.night)
    try captureEntries(app, mode: "night", palette: .night).forEach(add)
  }

  @MainActor
  func testTimersNight() throws {
    try timers(.night, mode: "night").forEach(add)
  }

  @MainActor
  func testPracticeNight() throws {
    try capturePractice(XCUIApplication(), mode: "night", palette: .night).forEach(add)
  }

  @MainActor
  func testFailedSaveNight() throws {
    add(try captureFailedSave(.night))
  }

  @MainActor
  func testSettingsNight() throws {
    try captureSettings(.night)
    try captureAccount(.night).forEach(add)
  }

  @MainActor
  func testDayLineNight() throws {
    add(try captureDayLineNearHour(.night))
  }

  @MainActor
  func testLogSheetsNight() throws {
    try captureLogSheets(.night).forEach(add)
  }
}
