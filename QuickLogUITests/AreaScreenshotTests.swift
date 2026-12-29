import XCTest

/// One walk per area (scripts/screenshot-sets). Each picture is taken in light and in dark on the way.
extension QuickLogScreenshotTests {
  @MainActor
  func testToday() throws {
    let app = try launchWithSyntheticJournal()
    let feed = element("runningFeed", in: app)
    let standard = try baselineMeasurements(app)
    let pages = try captureJournal(app)
    show(.dark)
    pause(1)
    try assertDarkTab("Timeline", in: app)
    app.tabBars.buttons["Timeline"].tap()
    try assertDarkTab("Today", in: app)

    // Largest text has its own layout: Stop and Switch stay pinned and the log buttons go full width.
    relaunchAtAX5(app)
    XCTAssertTrue(feed.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(feed.frame.height, standard.feedHeight)
    assertPinned(app, "stopNursing", "switchSide")
    XCTAssertTrue(element("pinnedTray", in: app).waitForExistence(timeout: 10))
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-nursing") {
      try assertAXTray(app, image: $0, palette: $1)
    }
    XCTAssertGreaterThan(app.buttons["logBottle"].frame.width, standard.buttonWidth)

    app.terminate()
    app.launchArguments.removeLast(2)
    app.launch()
    try captureEstimate(app, named: "quick-log-light-\(pages + 1)")
    app.terminate()
    try captureConfirmations()
  }

  /// Save confirmations (#451), kept on screen: the real one leaves after 4 s.
  @MainActor
  private func captureConfirmations() throws {
    let app = try launchOnFreshSimulator(
      arguments: ["-syntheticJournal", "-syntheticKeepSavedBanner", "-AppleLocale", "en_US"])
    let button = app.buttons["logDiaper"]
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    let frame = button.frame
    let touchX = min(max(app.frame.midX, frame.minX + 24), frame.maxX - 24)
    let start = button.coordinate(
      withNormalizedOffset: CGVector(dx: (touchX - frame.minX) / frame.width, dy: 0.5))
    let direction: CGFloat = frame.midY < app.frame.midY ? 1 : -1
    start.press(
      forDuration: 0.5, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120 * direction)))
    let detail = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '15 minutes ago'"))
      .firstMatch
    XCTAssertTrue(detail.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "quick-log-light-radial-saved") { _, _ in
      let text = try renderedText(in: detail)
      XCTAssertTrue(text.filter { !$0.isWhitespace }.contains("15minago"), text)
    }

    choose(app.buttons["Wet"], from: button)
    assertSaved("Wet diaper saved", in: app)
    try shoot(app, named: "quick-log-light-wet-diaper-saved")
    tapWhenEnabled(app.buttons["logBottle"])
    enterAmount("120", in: app)
    tapWhenEnabled(app.buttons["saveBottle"])
    assertSaved("Bottle saved", in: app)
    try shoot(app, named: "quick-log-light-bottle-saved")
  }

  @MainActor
  func testTimeline() throws {
    let app = try launchWithSyntheticJournal(extra: ["-qaHoldRemovalUndo", "YES"])
    exerciseCorrections(app)
    try captureEntries(app)
    try exerciseTimelineSwipe(app)
    try capturePumpEditor(app)
    app.terminate()
    try captureNursingSplits()
  }

  /// Starts idle: the seeded nursing stops first.
  @MainActor
  func testTimers() throws {
    let app = try launchWithSyntheticJournal()
    let stop = app.buttons["stopNursing"]
    waitForBannerToClear(app)
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    app.terminate()
    app.launch()
    try exerciseTimers(app)
  }

  @MainActor
  func testPractice() throws { try capturePractice() }

  @MainActor
  func testCaregivers() throws { try captureCaregivers() }

  @MainActor
  func testFailedSave() throws {
    try captureFailedSave()
    try captureAX5FailedSaves()
  }

  @MainActor
  func testSettings() throws { try captureSettings() }

  @MainActor
  func testAccount() throws {
    try captureAccount()
    try captureAccount(accessibility: true)
  }

  @MainActor
  func testEstimates() throws {
    try captureAutomatic()
    try captureEstimateDetails()
  }

  @MainActor
  func testDayLine() throws { try captureDayLineNearHour() }

  @MainActor
  func testLogSheets() throws { try captureLogSheets() }
}
