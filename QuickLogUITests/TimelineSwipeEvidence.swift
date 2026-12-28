import XCTest

/// Only real touch shows it: a scroll, tap or half swipe deletes an entry nobody chose, or a row can no longer be
/// edited (#770).
extension QuickLogScreenshotTests {
  @MainActor
  func exerciseTimelineSwipe(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let note = row("timelineRow", labeled: "Note: \(Self.note)", in: app)
    let diaper = row("timelineRow", labeled: "Diaper, dirty", in: app)
    let delete = app.buttons["Delete"]
    let undo = app.buttons["entryUndo"]
    try captureSwipe(on: note, named: "timeline-swipe-light", in: app)
    revealRow(diaper, in: app)
    revealRow(note, in: app)

    // Scrolling, also a little sideways, opens nothing.
    for sideways: CGFloat in [0, -50] {
      drag(note, by: CGVector(dx: sideways, dy: -160))
      XCTAssertFalse(delete.exists)
      drag(app.timelineList, from: 0.4, to: 0.7)
      revealRow(note, in: app)
    }

    // Each way out closes the row and keeps the entry.
    let closers: [(String, () -> Void)] = [
      ("swipe back", { self.drag(note, from: 0.5, by: CGVector(dx: 160, dy: 0)) }),
      // The heading above the newest row.
      (
        "tap elsewhere",
        { note.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.3)).tap() }
      ),
      ("scroll", { self.drag(app.timelineList, from: 0.6, to: 0.5) }),
    ]
    for (name, close) in closers {
      revealRow(note, in: app)
      openSwipe(on: note, in: app)
      close()
      XCTAssertTrue(delete.waitForNonExistence(timeout: 10), "\(name) left Delete open")
      XCTAssertTrue(note.exists && !undo.exists, "\(name) removed the entry")
    }

    revealRow(diaper, in: app)
    revealRow(note, in: app)
    openSwipe(on: note, in: app)
    openSwipe(on: diaper, in: app)
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Delete'")).count, 1)
    XCTAssertLessThan(diaper.frame.minX, note.frame.minX, "The second row must close the first")
    delete.tap()
    XCTAssertTrue(diaper.waitForNonExistence(timeout: 10))
    XCTAssertTrue(note.exists)
    tapWhenEnabled(undo)
    XCTAssertTrue(diaper.waitForExistence(timeout: 10))

    try captureRemoval(of: note, named: "timeline-swipe-undo-light", in: app)
    revealRow(note, in: app)
    note.tap()
    XCTAssertTrue(app.navigationBars["Edit note"].waitForExistence(timeout: 10))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Edit note"].waitForNonExistence(timeout: 10))
  }

  /// Largest text, from the entry editor of an open journal.
  @MainActor
  func captureAX5Swipe(_ app: XCUIApplication) throws {
    app.buttons["Cancel"].tap()
    openNote(from: "addEntry", in: app)
    typeFocused("Nap", into: element("noteText", in: app))
    app.buttons["entrySave"].tap()
    let nap = row("timelineRow", labeled: "Note: Nap", in: app)
    XCTAssertTrue(nap.waitForExistence(timeout: 10))
    waitForBannerToClear(app)
    try captureSwipe(on: nap, named: "timeline-swipe-ax5-light", in: app)
    try captureRemoval(of: nap, named: "timeline-swipe-undo-ax5-light", in: app)
  }

  @MainActor
  private func captureSwipe(
    on row: XCUIElement, named name: String, in app: XCUIApplication
  ) throws {
    try shoot(
      app, named: name,
      enter: { mode in
        self.show(mode)  // A change of appearance would close the row.
        self.pause(1)
        self.closeSwipe(in: app)
        self.revealRow(row, in: app)
        self.openSwipe(on: row, in: app)
      })
    closeSwipe(in: app)
  }

  /// A long swipe removes the entry and Undo brings it back, once in each mode.
  @MainActor
  private func captureRemoval(
    of row: XCUIElement, named name: String, in app: XCUIApplication
  ) throws {
    let undo = app.buttons["entryUndo"]
    try shoot(
      app, named: name,
      enter: { mode in
        self.show(mode)
        self.restore(row, in: app)
        self.revealRow(row, in: app)
        self.drag(row, by: CGVector(dx: -row.frame.width * 0.8, dy: 0))
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "A long swipe must remove the entry")
        self.assertSaved("Entry removed from Timeline", in: app)
        XCTAssertFalse(row.exists)
      })
    restore(row, in: app)
  }

  @MainActor
  private func restore(_ row: XCUIElement, in app: XCUIApplication) {
    let undo = app.buttons["entryUndo"]
    if undo.exists { tapWhenEnabled(undo) }
    XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
    waitForBannerToClear(app)
    revealRow(row, in: app)
  }

  @MainActor
  private func openSwipe(on row: XCUIElement, in app: XCUIApplication) {
    drag(row, by: CGVector(dx: -110, dy: 0))
    let delete = app.buttons["Delete"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10), "A short swipe must show Delete")
    XCTAssertTrue(settled(delete))
    XCTAssertGreaterThanOrEqual(delete.frame.height, 44)
    XCTAssertTrue(row.exists && !app.buttons["entryUndo"].exists, "A short swipe removed the entry")
  }

  @MainActor
  private func closeSwipe(in app: XCUIApplication) {
    let delete = app.buttons["Delete"]
    if delete.exists { drag(app.timelineList, from: 0.5, to: 0.6) }
    XCTAssertTrue(delete.waitForNonExistence(timeout: 10))
  }

  /// Rows leave the List's tree off screen: go up first, then down to the row.
  @MainActor
  private func revealRow(_ row: XCUIElement, in app: XCUIApplication) {
    func shown() -> Bool {
      guard row.exists, row.isHittable else { return false }
      let dock = app.buttons["stopNursing"]
      let bottom = min(
        app.tabBars.firstMatch.frame.minY, dock.exists ? dock.frame.minY : .infinity)
      return row.frame.minY >= app.navigationBars.firstMatch.frame.maxY
        && row.frame.maxY <= bottom - 8
    }
    let upward = Array(repeating: (from: CGFloat(0.3), to: CGFloat(0.7)), count: 3)
    let downward = Array(repeating: (from: CGFloat(0.6), to: CGFloat(0.45)), count: 12)
    for step in upward + downward {
      if shown() { break }
      drag(app.timelineList, from: step.from, to: step.to)
    }
    XCTAssertTrue(shown() && settled(row), "Row not reachable: \(row)")
  }

  /// Slow, with a hold at the end: no momentum. Starts near the right edge.
  @MainActor
  private func drag(_ row: XCUIElement, from startX: CGFloat = 0.85, by offset: CGVector) {
    let start = row.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: 0.5))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(offset), withVelocity: .default,
      thenHoldForDuration: 0.3)
  }
}
