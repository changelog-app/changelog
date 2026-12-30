import XCTest

/// Only the running app shows it: a drawer swiped away without its change, or one that can't be closed (#882).
extension QuickLogScreenshotTests {
  @MainActor
  func testEntryEdit() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaEntryEditFixture", "YES",
        "-qaHoldRemovalUndo", "YES", "-qaInAppTimersOnly",
      ] + Self.english)
    try captureEditDrawers(in: app)
    try captureNursingEdit(in: app)
    try checkSwipeSaves(in: app)
    try captureNewNote(in: app)
    relaunchAtAX5(app)
    try captureLargestEdit(in: app)
  }

  @MainActor
  func captureEditDrawers(in app: XCUIApplication) throws {
    for (row, name) in [
      ("Bottle, ", "bottle"), ("Diaper, ", "diaper"), ("Pump, ", "pump"), ("Note: ", "note"),
      ("Weight ", "growth"),
    ] {
      openEntry(row, in: app)
      try shoot(app, named: "entry-edit-\(name)-light")
      closeEntry(in: app)
    }
    XCTAssertFalse(app.buttons["entryUndo"].exists, "A drawer without a change wrote something")
  }

  @MainActor
  func captureNursingEdit(in app: XCUIApplication) throws {
    openEntry("Nursing, ", in: app)
    try shoot(app, named: "entry-edit-nursing-light")
    app.buttons["nursingTimer"].tap()
    XCTAssertTrue(element("endedStepper", in: app).waitForNonExistence(timeout: 10))
    try shoot(app, named: "entry-edit-running-light")
    app.buttons["nursingPast"].tap()
    app.buttons["nursingSide.left"].tap()
    XCTAssertTrue(element("nursingSplitNotice", in: app).waitForExistence(timeout: 10))
    try shoot(app, named: "entry-edit-side-light")
    // The feed took 20 minutes.
    for _ in 0..<5 { app.buttons["endedEarlier"].tap() }
    let drawer = app.scrollViews.containing(.any, identifier: "startedStepper").firstMatch
    drag(drawer, from: 0.8, to: 0.3)
    try shoot(app, named: "entry-edit-wrong-light")
    closeEntry(in: app)
    XCTAssertFalse(app.buttons["entryUndo"].exists, "A wrong value was saved")
    try shoot(app, named: "entry-edit-refused-light")
  }

  @MainActor
  func checkSwipeSaves(in app: XCUIApplication) throws {
    openEntry("Diaper, wet", in: app)
    app.buttons["diaperKind.dirty"].tap()
    let title = app.navigationBars["Edit diaper"]
    let top = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 500)))
    XCTAssertTrue(title.waitForNonExistence(timeout: Self.busyTimeout), "The swipe did not close")
    XCTAssertTrue(app.buttons["entryUndo"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(timelineRow("Diaper, dirty", in: app).waitForExistence(timeout: 10))
    try shoot(app, named: "entry-edit-saved-light")
    app.buttons["entryUndo"].tap()
    XCTAssertTrue(timelineRow("Diaper, wet", in: app).waitForExistence(timeout: 10))
  }

  @MainActor
  func captureNewNote(in app: XCUIApplication) throws {
    let text = "Quiet afternoon."
    for reopened in [false, true] {
      tapWhenEnabled(app.buttons["logAnything"])
      tapWhenEnabled(app.buttons["logPicker.note"])
      let field = element("noteText", in: app)
      XCTAssertTrue(field.waitForExistence(timeout: Self.busyTimeout))
      if reopened {
        XCTAssertEqual(field.value as? String, text, "The text was lost")
        try shoot(app, named: "entry-edit-new-note-light")
      } else {
        typeFocused(text, into: field)
      }
      tapWhenEnabled(app.buttons["Cancel"])
      XCTAssertTrue(field.waitForNonExistence(timeout: 10))
    }
  }

  @MainActor
  func captureLargestEdit(in app: XCUIApplication) throws {
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    let last = timelineRow("Weight ", in: app)
    for _ in 0..<6 where !last.isHittable { app.swipeUp(velocity: .fast) }
    last.tap()
    XCTAssertTrue(app.buttons["entryDone"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "entry-edit-ax5-light")
  }

  @MainActor
  private func openEntry(_ label: String, in app: XCUIApplication) {
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    let row = timelineRow(label, in: app)
    if !row.isHittable { app.showEntries() }
    row.tap()
    XCTAssertTrue(app.buttons["entryDone"].waitForExistence(timeout: Self.busyTimeout))
  }

  @MainActor
  private func closeEntry(in app: XCUIApplication) {
    let done = app.buttons["entryDone"]
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: Self.busyTimeout), "Done left the drawer open")
  }
}
