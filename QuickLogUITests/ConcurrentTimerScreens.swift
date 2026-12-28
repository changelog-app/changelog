import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testShortPumpStop() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T12:00", "-qaRadialClock", "YES",
        "-syntheticJournal", "-syntheticKeepSavedBanner",
      ])
    choose(app.buttons["Start pumping"], from: app.buttons["logPump"])
    tapWhenEnabled(app.buttons["stopPumping"])
    let note = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Pump saved, under 1 minute"))
      .firstMatch
    XCTAssertTrue(note.waitForExistence(timeout: Self.busyTimeout))
    try shoot(
      app, scroll: app.scrollViews.firstMatch, named: "short-pump-stop-light",
      check: { _, mode in XCTAssertTrue(note.exists, "\(mode) lost the note") })
  }

  @MainActor
  func exerciseConcurrentTimers(_ app: XCUIApplication) throws {
    func captureState(_ state: String) throws {
      try shoot(app, scroll: app.scrollViews.firstMatch, named: "quick-log-light-\(state)")
    }

    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["logPump"].isHittable)
    try captureState("idle")
    try exerciseEntrySheets(app, capture: captureState)

    let feed = element("runningFeed", in: app)
    let pump = element("runningPump", in: app)
    waitForBannerToClear(app)
    tapWhenEnabled(app.buttons["logNursing"])
    tapWhenEnabled(app.buttons["No side"])
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["logPump"].isHittable)
    XCTAssertFalse(pump.exists)
    let setSide = app.buttons["switchSide"]
    XCTAssertEqual(setSide.label, "Set side")
    waitForBannerToClear(app)
    try captureState("nursing")
    choose(app.buttons["Left"], from: setSide)
    waitForLabel(setSide, "Switch to right", in: app)
    XCTAssertEqual(feed.label, "Nursing, left side")

    choose(app.buttons["Start pumping"], from: app.buttons["logPump"])
    XCTAssertTrue(pump.waitForExistence(timeout: Self.busyTimeout))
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
  }

  @MainActor
  func captureFailedSave() throws {
    let app = try launchOnFreshSimulator(
      arguments: ["-syntheticJournal", "-syntheticSaveFailure", "diaper"])
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 10))
    start.tap()
    let left = app.buttons["Left"]
    XCTAssertTrue(left.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    left.tap()

    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    let diaper = app.buttons["logDiaper"]
    XCTAssertTrue(diaper.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    diaper.tap()
    let wet = app.buttons["Wet"]
    XCTAssertTrue(wet.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    wet.tap()

    let retry = app.buttons["Retry saving the diaper"]
    XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    let discard = app.buttons["Discard the diaper"]
    XCTAssertTrue(element("runningFeed", in: app).exists)
    for button in [retry, discard, stop] {
      XCTAssertTrue(button.isHittable)
      XCTAssertTrue(button.isEnabled)
    }
    try shoot(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-light-save-failed")
  }

  @MainActor
  func captureAX5FailedSaves() throws {
    for timers in [0, 2] {
      let verifyFailureOrder = timers == 0
      let repeatFailure = verifyFailureOrder ? ["-syntheticSaveFailure", "diaper"] : []
      let app = try launchOnFreshSimulator(
        arguments: [
          "-syntheticJournal", "-syntheticSaveFailure", "diaper",
          "-UIPreferredContentSizeCategoryName",
          UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ] + repeatFailure)
      if timers > 0 {
        choose(app.buttons["Left"], from: app.buttons["logNursing"])
        XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
      }
      if timers == 2 { startAXPump(app) }
      if timers > 0 { waitForBannerToClear(app) }
      submitDiaper(in: app)

      let warning = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Couldn't save the diaper"))
        .firstMatch
      let retry = app.buttons["Retry saving the diaper"]
      let discard = app.buttons["Discard the diaper"]
      let tabs = app.tabBars.buttons
      for screen in ["Today", "Timeline"] {
        if screen == "Timeline" { tabs[screen].tap() }
        XCTAssertTrue(warning.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
        let layout = try TodayLayout.settled(in: app)
        for control in [warning, retry, discard] {
          XCTAssertTrue(control.isHittable, control.debugDescription)
          XCTAssertGreaterThanOrEqual(control.frame.minY, layout.viewport.minY - 4)
          XCTAssertLessThanOrEqual(control.frame.maxY, layout.clearanceTop + 4)
        }
        XCTAssertLessThan(warning.frame.maxY, retry.frame.minY)
        XCTAssertTrue(retry.isEnabled && discard.isEnabled)
        try shoot(
          app, scroll: app.journalScroll,
          named: "save-failed-\(screen.lowercased())-light-ax5-\(timers)")
      }
      if verifyFailureOrder {
        tabs["Today"].tap()
        try assertNewestFailureRevealed(in: app)
      }
    }
  }

  @MainActor
  private func assertNewestFailureRevealed(in app: XCUIApplication) throws {
    let retry = app.buttons.matching(NSPredicate(format: "label == %@", "Retry saving the diaper"))
    let wet = retry.matching(NSPredicate(format: "value BEGINSWITH %@", "Wet diaper")).firstMatch
    let mixed = retry.matching(NSPredicate(format: "value BEGINSWITH %@", "Mixed diaper"))
      .firstMatch
    XCTAssertTrue(wet.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))

    let scroll = app.scrollViews.firstMatch
    for _ in 0..<5 where wet.isHittable { drag(scroll, from: 0.85, to: 0.2) }
    XCTAssertFalse(wet.isHittable, "Test must start the second save below the failure banner")
    XCTAssertLessThan(wet.frame.maxY, try TodayLayout.settled(in: app).viewport.minY)

    submitDiaper(in: app, kind: "Mixed")
    XCTAssertTrue(mixed.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    let viewport = try TodayLayout.settled(in: app).viewport
    XCTAssertTrue(viewport.insetBy(dx: -4, dy: -4).contains(mixed.frame))
    XCTAssertEqual(retry.count, 2)
    XCTAssertLessThan(mixed.frame.minY, wet.frame.minY, "Newest failure must be first")
  }

  @MainActor
  private func submitDiaper(in app: XCUIApplication, kind: String? = nil) {
    tapWhenEnabled(app.buttons["logAnything"])
    let diaper = app.buttons["logPicker.diaper"]
    revealLogSheetControl(
      diaper, in: app.scrollViews.containing(.button, identifier: "logPicker.bottle").firstMatch)
    tapWhenEnabled(diaper)
    if let kind {
      let tile = app.buttons[kind]
      revealLogSheetControl(
        tile, in: app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch)
      tapWhenEnabled(tile)
    }
    tapWhenEnabled(app.buttons["saveDiaper"])
  }

  @MainActor
  private func exerciseEntrySheets(
    _ app: XCUIApplication, capture: (String) throws -> Void
  ) throws {
    app.buttons["logBottle"].tap()
    XCTAssertTrue(app.buttons["Formula"].isSelected)
    XCTAssertFalse(app.buttons["Mixed"].exists)
    let amount = element("amountValue", in: app)
    XCTAssertEqual(amount.value as? String, "120 milliliters")
    try capture("bottle-sheet")
    app.buttons["Cancel"].tap()

    app.buttons["logPump"].tap()
    app.buttons["Log a past pump"].tap()
    XCTAssertTrue(amount.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(amount.value as? String, "Not set")
    enterAmount("90", in: app, field: "pumpAmount")
    try capture("pump-sheet")
    app.buttons["savePump"].tap()
    assertSaved("Pump saved", in: app)

    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.pump"])
    tapWhenEnabled(app.buttons["Past pump"])
    XCTAssertTrue(amount.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(amount.value as? String, "90 milliliters")
    tapWhenEnabled(app.buttons["Clear amount"])
    XCTAssertEqual(amount.value as? String, "Not set")
    tapWhenEnabled(app.buttons["Start timer"])
    XCTAssertTrue(amount.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["Past pump"])
    XCTAssertTrue(amount.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(amount.value as? String, "Not set")
    tapWhenEnabled(app.buttons["Cancel"])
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
    XCTAssertEqual(element("amountValue", in: app).value as? String, "90 milliliters")
    XCTAssertTrue(app.buttons["addPumpAmount"].isEnabled)
    try capture("pump-after-stop")
    app.buttons["undoStop"].tap()
    XCTAssertTrue(pump.waitForExistence(timeout: 10))
    XCTAssertTrue(feed.exists)

    stopNursing.tap()
    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(pump.exists)
    waitForBannerToClear(app)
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
    waitForBannerToClear(app)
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
    enterAmount("60", in: app, field: "pumpAmount")
    app.buttons["addPumpAmount"].tap()
    assertSaved("Pump amount saved", in: app)
    XCTAssertTrue(element("lastPump", in: app).label.contains("60 milliliters"))
  }
}
