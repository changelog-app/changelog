import XCTest

/// Only real touch shows it: a scroll, a tap or half a swipe deletes an entry nobody chose, a deleted one can't be
/// brought back, or a row can no longer be corrected (#770).
extension QuickLogScreenshotTests {
  @MainActor
  func testTimelineSwipe() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaDayLineFixture", "YES",
        "-qaHoldRemovalUndo", "YES", "-qaInAppTimersOnly",
      ] + Self.english)
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    app.showEntries()
    try shoot(app, scroll: app.timelineList, named: "timeline-light-1")
    let mixed = timelineRow("Diaper, mixed", in: app)
    try checkSwipes(on: mixed, in: app)
    try checkEditor(of: mixed, in: app)
  }

  @MainActor
  private func checkSwipes(on row: XCUIElement, in app: XCUIApplication) throws {
    let delete = app.buttons["Delete"]
    let undo = app.buttons["entryUndo"]
    revealRow(row, in: app)
    for sideways: CGFloat in [0, -50] {
      drag(row, by: CGVector(dx: sideways, dy: -120))
      XCTAssertFalse(delete.exists, "Scrolling opened Delete")
      revealRow(row, in: app)
    }

    try shoot(
      app, named: "timeline-swipe-light",
      enter: { mode in
        self.show(mode)  // A change of appearance would close the row.
        self.pause(1)
        self.closeSwipe(in: app)
        self.revealRow(row, in: app)
        self.drag(row, by: CGVector(dx: -110, dy: 0))
        XCTAssertTrue(delete.waitForExistence(timeout: 10), "A short swipe must show Delete")
      })
    closeSwipe(in: app)
    revealRow(row, in: app)
    XCTAssertFalse(undo.exists, "Half a swipe removed the entry")

    drag(row, by: CGVector(dx: -row.frame.width * 0.8, dy: 0))
    XCTAssertTrue(undo.waitForExistence(timeout: 10), "A long swipe must remove the entry")
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    tapWhenEnabled(undo)
    XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
    revealRow(row, in: app)
  }

  /// A tap opens the entry: change it, then delete it there.
  @MainActor
  private func checkEditor(of mixed: XCUIElement, in app: XCUIApplication) throws {
    mixed.tap()
    tapWhenEnabled(app.buttons["entryDiaperKind"])
    tapWhenEnabled(app.buttons["entryDiaperKind.dirty"])
    try shoot(app, named: "timeline-edit-light")
    let save = app.buttons["entrySave"]
    tapWhenEnabled(save)
    XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(mixed.waitForNonExistence(timeout: Self.busyTimeout), "The old entry stayed")
    let changed = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label CONTAINS[c] 'dirty' AND value CONTAINS '11:48'"))
      .firstMatch
    revealRow(changed, in: app)

    changed.tap()
    let remove = app.buttons["entryDelete"]
    tapWhenEnabled(remove)
    tapWhenEnabled(app.buttons["Remove from timeline"].firstMatch)
    XCTAssertTrue(remove.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(changed.waitForNonExistence(timeout: Self.busyTimeout), "The entry stayed")
    tapWhenEnabled(app.buttons["entryUndo"])
    revealRow(changed, in: app)
  }

  @MainActor
  private func closeSwipe(in app: XCUIApplication) {
    let delete = app.buttons["Delete"]
    if delete.exists { drag(app.timelineList, from: 0.5, to: 0.6) }
    XCTAssertTrue(delete.waitForNonExistence(timeout: 10), "Scrolling left Delete open")
  }

  /// Slow, with a hold at the end: no momentum. Starts near the right edge.
  @MainActor
  private func drag(_ row: XCUIElement, by offset: CGVector) {
    let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(offset), withVelocity: .default,
      thenHoldForDuration: 0.3)
  }
}
