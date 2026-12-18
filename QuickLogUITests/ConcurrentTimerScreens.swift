import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testPumpStopBannerKeepsEstimateAboveTray() throws {
    let app = try launchOnFreshSimulator(
      .light, estimateEnabled: true, arguments: ["-syntheticJournal", "-syntheticKeepSavedBanner"])
    let logPump = app.buttons["logPump"]
    XCTAssertTrue(logPump.wait(for: \.isHittable, toEqual: true, timeout: 10))
    logPump.tap()
    let start = app.buttons["Start pumping"]
    XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 10))
    start.tap()
    let stop = app.buttons["stopPumping"]
    XCTAssertTrue(stop.wait(for: \.isHittable, toEqual: true, timeout: 10))
    stop.tap()
    let skip = app.buttons["skipPumpAmount"]
    XCTAssertTrue(skip.wait(for: \.isHittable, toEqual: true, timeout: 10))
    skip.tap()

    if !element("nextFeedEstimate", in: app).isHittable { app.scrollViews.firstMatch.swipeUp() }
    try assertPumpBannerClearance(app)
  }

  @MainActor
  func exerciseConcurrentTimers(
    _ app: XCUIApplication, mode: String, palette: Palette
  ) throws -> [XCTAttachment] {
    var attachments: [XCTAttachment] = []
    func captureState(_ state: String) throws {
      attachments.append(
        try capture(
          app, scroll: app.scrollViews.firstMatch, named: "quick-log-\(mode)-\(state)",
          palette: palette))
    }

    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["logPump"].isHittable)
    try captureState("idle")
    try exerciseEntrySheets(app, capture: captureState)

    let feed = element("runningFeed", in: app)
    let pump = element("runningPump", in: app)
    app.buttons["logNursing"].tap()
    // iOS 27 (#401 run 50265498398, #406 run 50277662745 failed here): the side choice can still be animating in,
    // and the running feed took over 10 s. Tap it once hittable; give the feed 20 s.
    let noSide = app.buttons["No side"]
    XCTAssertTrue(noSide.wait(for: \.isHittable, toEqual: true, timeout: 10))
    noSide.tap()
    XCTAssertTrue(feed.waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["logPump"].isHittable)
    XCTAssertFalse(pump.exists)
    let setSide = app.buttons["switchSide"]
    XCTAssertEqual(setSide.label, "Set side")
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    try captureState("nursing")
    setSide.tap()
    app.buttons["Left"].tap()
    let switchLabel = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "Switch to right"), object: setSide)
    XCTAssertEqual(XCTWaiter.wait(for: [switchLabel], timeout: 10), .completed)
    XCTAssertEqual(feed.label, "Nursing, left side")

    app.buttons["logPump"].tap()
    app.buttons["Start pumping"].tap()
    XCTAssertTrue(pump.waitForExistence(timeout: 10))
    app.terminate()
    app.launch()
    XCTAssertTrue(pump.waitForExistence(timeout: 10))
    XCTAssertTrue(feed.exists)
    XCTAssertLessThan(feed.frame.minY, pump.frame.minY)
    XCTAssertEqual(app.buttons["stopNursing"].label, "Stop nursing")
    XCTAssertEqual(app.buttons["stopPumping"].label, "Stop pumping")
    try captureState("both")
    try assertTodayBottom(app, rows: ["lastBottle", "lastDiaper"], showsEstimate: false)
    try captureState("both-bottom")
    try exerciseIndependentStops(app, capture: captureState)
    exerciseDeferredPumpAmount(app)
    return attachments
  }

  @MainActor
  func captureFailedSave(_ palette: Palette) throws -> XCTAttachment {
    let app = try launchOnFreshSimulator(
      palette, arguments: ["-syntheticJournal", "-syntheticSaveFailure", "diaper"])
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 10))
    start.tap()
    let left = app.buttons["Left"]
    XCTAssertTrue(left.waitForExistence(timeout: 10))
    left.tap()

    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    let diaper = app.buttons["logDiaper"]
    XCTAssertTrue(diaper.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    diaper.tap()
    let wet = app.buttons["Wet"]
    XCTAssertTrue(wet.waitForExistence(timeout: 10))
    wet.tap()

    let retry = app.buttons["Retry saving the diaper"]
    XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    let discard = app.buttons["Discard the diaper"]
    XCTAssertTrue(element("runningFeed", in: app).exists)
    for button in [retry, discard, stop] {
      XCTAssertTrue(button.isHittable)
      XCTAssertTrue(button.isEnabled)
    }
    return try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-\(palette.rawValue)-save-failed",
      palette: palette)
  }

  @MainActor
  private func exerciseEntrySheets(
    _ app: XCUIApplication, capture: (String) throws -> Void
  ) throws {
    app.buttons["logBottle"].tap()
    XCTAssertTrue(app.buttons["Formula"].isSelected)
    XCTAssertFalse(app.buttons["Mixed"].exists)
    try capture("bottle-sheet")
    app.buttons["Cancel"].tap()

    app.buttons["logPump"].tap()
    app.buttons["Log a past pump"].tap()
    app.buttons["amountChip90"].tap()
    try capture("pump-sheet")
    app.buttons["savePump"].tap()
    assertSaved("Pump saved on this iPhone", in: app)
  }

  @MainActor
  private func exerciseIndependentStops(
    _ app: XCUIApplication, capture: (String) throws -> Void
  ) throws {
    let stopNursing = app.buttons["stopNursing"]
    let stopPump = app.buttons["stopPumping"]
    app.tabBars.buttons["Timeline"].tap()
    let rows = app.buttons.matching(identifier: "timelineRow")
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(rows.element(boundBy: 0).label.hasPrefix("Nursing"))
    XCTAssertTrue(rows.element(boundBy: 1).label.hasPrefix("Pump"))
    XCTAssertTrue(stopNursing.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(stopPump.wait(for: \.isHittable, toEqual: true, timeout: 10))
    app.tabBars.buttons["Today"].tap()

    let pump = element("runningPump", in: app)
    let feed = element("runningFeed", in: app)
    stopPump.tap()
    let skip = app.buttons["skipPumpAmount"]
    XCTAssertTrue(skip.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["addPumpAmount"].isEnabled)
    try capture("pump-after-stop")
    app.buttons["undoStop"].tap()
    XCTAssertTrue(pump.waitForExistence(timeout: 10))
    XCTAssertTrue(feed.exists)

    stopNursing.tap()
    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(pump.exists)
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    try capture("pumping")
    try assertTodayBottom(
      app, rows: ["lastNursing", "lastBottle", "lastDiaper"], showsEstimate: true)
    try capture("pumping-bottom")
    stopPump.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 10))
    skip.tap()
    XCTAssertTrue(app.buttons["logPump"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["logNursing"].isHittable)
    XCTAssertFalse(pump.exists)
    XCTAssertFalse(feed.exists)
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    try assertTodayBottom(app, rows: ["lastBottle", "lastPump", "lastDiaper"], showsEstimate: true)
  }

  @MainActor
  private func exerciseDeferredPumpAmount(_ app: XCUIApplication) {
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["logPump"].waitForExistence(timeout: 10))
    let row = app.buttons["lastPump"]
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<4 where !row.isHittable { scroll.swipeUp() }
    XCTAssertTrue(row.isHittable)
    row.tap()
    app.buttons["amountChip60"].tap()
    app.buttons["addPumpAmount"].tap()
    assertSaved("Pump amount saved on this iPhone", in: app)
    XCTAssertTrue(element("lastPump", in: app).label.contains("60 milliliters"))
  }
}
