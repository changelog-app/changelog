import UIKit
import XCTest

final class QuickLogScreenshotTests: EvidenceTestCase {
  @MainActor
  func baselineMeasurements(_ app: XCUIApplication) throws -> (
    feedHeight: CGFloat, buttonWidth: CGFloat
  ) {
    let snapshot = try app.snapshot()
    let feed = try XCTUnwrap(snapshotNode(snapshot) { $0.identifier == "runningFeed" })
    let bottle = try XCTUnwrap(snapshotNode(snapshot) { $0.identifier == "logBottle" })
    return (feed.frame.height, bottle.frame.width)
  }

  @MainActor
  func testTimelineNoteCanBeEditedAndRemoved() throws {
    // Kept banners: each save's banner stays until the next save replaces it, so slow simulators
    // cannot miss the 4 s window (flake sweep 2026-12-17).
    let app = try launchOnFreshSimulator(arguments: [
      "-syntheticJournal", "-syntheticKeepSavedBanner",
    ])
    exerciseTimelineNote(app)
  }

  /// Only a real change of app state shows it: the log, its scroll position or a typed amount is gone after an unlock.
  @MainActor
  func testReturningKeepsContentAndScroll() throws {
    let app = try launchOnFreshSimulator(arguments: [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaDayLineFixture", "YES",
      "-qaInAppTimersOnly",
    ])
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let row = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle, 75 milliliters")).firstMatch
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: 10))
    XCTAssertFalse(row.exists && row.isHittable, "The row must need scrolling")
    for _ in 0..<6 where !(row.exists && row.isHittable) {
      drag(app.timelineList, from: 0.7, to: 0.3)
    }
    XCTAssertTrue(settled(row))
    let place = row.frame

    // Control Center keeps the app inactive in the foreground; Notification Center can background it (50148218472).
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0))
    top.press(
      forDuration: 0.1,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6)))
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(row.exists)
    XCTAssertEqual(row.frame, place)
    let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
    bottom.press(
      forDuration: 0.1,
      thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))

    leaveAndReturn(to: app)
    XCTAssertTrue(row.wait(for: \.frame, toEqual: place, timeout: 10), "Timeline lost its place")

    tapWhenEnabled(app.tabBars.buttons["Today"])
    tapWhenEnabled(app.buttons["logBottle"])
    // The day's last bottle fills in 120.
    tapWhenEnabled(app.buttons["Clear bottle defaults"])
    element("amountValue", in: app).tap()
    let amount = app.textFields["bottleAmount"]
    typeFocused("75", into: amount)
    leaveAndReturn(to: app)
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    XCTAssertEqual(amount.value as? String, "75")
    XCTAssertTrue(app.navigationBars["Bottle"].exists)
  }

  @MainActor
  private func leaveAndReturn(to app: XCUIApplication) {
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(
      app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
  }

  @MainActor
  func launchWithSyntheticJournal(extra: [String] = []) throws -> XCUIApplication {
    // Its own journal: a pump another test logged moves Today's rows under the banner, and the widget editor needs an
    // empty default one.
    let app = try launchOnFreshSimulator(
      estimateEnabled: true,
      arguments: ["-qaJournal", UUID().uuidString, "-qaInAppTimersOnly"] + extra)
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Nothing here yet. Your first entry starts the day."].exists)
    XCTAssertEqual(
      element("nextFeedEstimate", in: app).label, "Next feed estimate: after the first feed")
    seedJournal(app)
    seedEntries(app)
    // Relaunch before capturing: the running session, switched side and records must survive.
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    return app
  }
}

extension QuickLogScreenshotTests {
  /// The number of pages.
  @MainActor
  func captureJournal(_ app: XCUIApplication) throws -> Int {
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["Today"].exists || app.navigationBars["Tonight"].exists)
    let feed = element("runningFeed", in: app)
    let tree = try app.snapshot()
    let runningFeed = try XCTUnwrap(snapshotNode(tree) { $0.identifier == "runningFeed" })
    XCTAssertEqual(runningFeed.label, "Nursing, right side")
    XCTAssertFalse((runningFeed.value as? String ?? "").isEmpty)
    XCTAssertNil(snapshotNode(tree) { $0.identifier == "nextFeedEstimate" })
    let bottle = element("lastBottle", in: app)
    let diaper = element("lastDiaper", in: app)

    let scroll = app.scrollViews.firstMatch
    let controls = ["logBottle", "stopNursing", "logDiaper", "logPump", "switchSide"].map {
      app.buttons[$0]
    }
    var remaining = [feed, bottle, diaper] + controls
    for page in 1...7 {
      try shoot(app, scroll: scroll, named: "quick-log-light-\(page)")
      remaining.removeAll { element in
        guard element.exists else { return false }
        let frame = element.frame
        // A pinned dock sits outside the scrolling content. Check it against the window instead.
        let bounds =
          element.elementType == .button ? app.frame : scroll.frame.intersection(app.frame)
        guard !frame.isEmpty && bounds.contains(frame) && element.isHittable else { return false }
        if element.identifier == "lastBottle" {
          XCTAssertTrue(element.label.hasPrefix("Bottle, 120 milliliters, formula"))
        } else if element.identifier == "lastDiaper" {
          XCTAssertTrue(element.label.hasPrefix("Diaper, wet"))
        }
        return true
      }
      if remaining.isEmpty { return page }
      // Start inside the records, not on the pinned controls.
      let visible = min(1, (dockTop(app) - scroll.frame.minY) / scroll.frame.height)
      drag(scroll, from: 0.85 * visible, to: 0.20 * visible)
    }
    XCTFail("Today did not show: \(remaining.map(\.debugDescription))")
    return 7
  }

  @MainActor
  func exerciseCorrections(_ app: XCUIApplication) {
    let tabs = app.tabBars.buttons
    let rows = app.buttons.matching(identifier: "timelineRow")
    tabs["Timeline"].tap()
    let wet = rows.matching(NSPredicate(format: "label == %@", "Diaper, wet")).firstMatch
    XCTAssertTrue(wet.waitForExistence(timeout: 10))
    wet.tap()
    app.buttons["entryDiaperKind"].tap()
    app.buttons["Dirty"].tap()
    let save = app.buttons["entrySave"]
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    let dirty = rows.matching(NSPredicate(format: "label == %@", "Diaper, dirty")).firstMatch
    XCTAssertTrue(dirty.waitForExistence(timeout: 10))
    tabs["Today"].tap()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(identifier: "lastDiaper")
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, dirty")).firstMatch
        .waitForExistence(timeout: 10))

    tabs["Timeline"].tap()
    let running = rows.firstMatch
    XCTAssertTrue(running.label.hasPrefix("Nursing"))
    running.tap()
    app.buttons["entryDelete"].tap()
    app.buttons["Remove from timeline"].tap()
    let undo = app.buttons["entryUndo"]
    XCTAssertTrue(undo.waitForExistence(timeout: 10))
    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
    undo.tap()
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    XCTAssertTrue(rows.firstMatch.label.hasPrefix("Nursing"))
    tabs["Today"].tap()
    XCTAssertEqual(element("runningFeed", in: app).label, "Nursing, right side")
  }
}
