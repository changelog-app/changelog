import XCTest
import notify

/// Only real touch shows it: sliding left after a hold deletes the entry instead of lowering its amount (#803).
extension QuickLogScreenshotTests {
  private static let bottle = "Bottle, 120 milliliters, formula"
  private static let pump = "Pump, 95 milliliters"

  @MainActor
  func testTimelineAmount() throws {
    let app = try launchOnFreshSimulator(arguments: [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-01-05T09:48", "-qaAmountFixture", "YES",
      "-qaHoldRemovalUndo", "YES",
    ])
    let bottle = amountRow(Self.bottle, in: app)
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    app.showEntries()
    checkTapSwipeAndScroll(app)
    try checkSlides(app)
    try captureAmounts(app)
    relaunchAtAX5(app)
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    app.showEntries()
    revealRow(bottle, in: app)
    try captureAmount(
      of: bottle, by: 36, shows: "130 mL", named: "timeline-amount-ax5-light", in: app)
  }

  @MainActor
  private func checkTapSwipeAndScroll(_ app: XCUIApplication) {
    let bottle = amountRow(Self.bottle, in: app)
    let delete = app.buttons["Delete"]
    bottle.tap()
    XCTAssertTrue(app.navigationBars["Edit bottle"].waitForExistence(timeout: 10))
    app.buttons["entryDone"].tap()
    XCTAssertTrue(app.navigationBars["Edit bottle"].waitForNonExistence(timeout: 10))

    slide(bottle, by: CGVector(dx: -110, dy: 0), holding: 0.05)
    XCTAssertTrue(delete.waitForExistence(timeout: 10), "A swipe without a hold must show Delete")
    XCTAssertTrue(settled(delete))
    let pump = amountRow(Self.pump, in: app)
    XCTAssertTrue(pump.isHittable)
    slide(pump, by: CGVector(dx: 0, dy: -60))
    XCTAssertEqual(
      amountProbe(app), "holds=0 swiped=false", "A row showing Delete must refuse a hold")
    XCTAssertTrue(delete.waitForNonExistence(timeout: 10), "The refused hold must scroll")
    app.showEntries()

    let before = bottle.frame.minY
    drag(app.timelineList, from: 0.6, to: 0.5)
    XCTAssertTrue(settled(bottle))
    XCTAssertLessThan(bottle.frame.minY, before - 30, "The list must still scroll")
    app.showEntries()
  }

  @MainActor
  private func checkSlides(_ app: XCUIApplication) throws {
    let bottle = amountRow(Self.bottle, in: app)
    let undo = app.buttons["entryUndo"]
    let place = bottle.frame.minY
    slide(bottle, by: CGVector(dx: 36, dy: 80))
    XCTAssertEqual(amountProbe(app), "holds=1 swiped=false")
    XCTAssertTrue(bottle.waitForExistence(timeout: 10), "Moving down must keep the amount")
    XCTAssertEqual(bottle.frame.minY, place, accuracy: 1, "The hold must not scroll")
    XCTAssertFalse(undo.exists)

    for (distance, amount) in [(36.0, 130), (-36, 110), (-230, 30)] {
      let bottle = amountRow(Self.bottle, in: app)
      slide(bottle, by: CGVector(dx: distance, dy: 0))
      let changed = amountRow("Bottle, \(amount) milliliters, formula", in: app)
      XCTAssertTrue(changed.waitForExistence(timeout: 10), "\(distance) pt must save \(amount) mL")
      XCTAssertFalse(app.buttons["Delete"].exists)
      assertSaved("Changes saved", in: app)
      if distance > 0 { try shoot(app, named: "timeline-amount-undo-light") }
      XCTAssertEqual(undo.label, "Undo")
      tapWhenEnabled(undo)
      XCTAssertTrue(bottle.waitForExistence(timeout: 10), "Undo must return 120 mL")
      XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
    }
    waitForBannerToClear(app)
    XCTAssertEqual(amountProbe(app), "holds=4 swiped=false", "Delete opened during a slide")
  }

  @MainActor
  private func captureAmounts(_ app: XCUIApplication) throws {
    let pump = amountRow(Self.pump, in: app)
    try captureAmount(
      of: amountRow(Self.bottle, in: app), by: 36, shows: "130 mL",
      named: "timeline-amount-up-light", in: app)
    try captureAmount(
      of: pump, by: -36, shows: "85 mL", named: "timeline-amount-down-light", in: app)
    try captureAmount(
      of: pump, by: -240, shows: "Minimum", named: "timeline-amount-limit-light", in: app)
  }

  /// A real slide that stays on screen, unsaved, after lift.
  @MainActor
  private func captureAmount(
    of row: XCUIElement, by distance: CGFloat, shows text: String, named name: String,
    in app: XCUIApplication
  ) throws {
    notify_post("com.kivarsha.changelog.qa-amount.keep")
    slide(row, by: CGVector(dx: distance, dy: 0))
    let amount = element("timelineAmount", in: app)
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    XCTAssertTrue(amount.label.contains(text), amount.label)
    try shoot(app, named: name)
    notify_post("com.kivarsha.changelog.qa-amount.release")
    XCTAssertTrue(amount.waitForNonExistence(timeout: 10))
    XCTAssertTrue(row.waitForExistence(timeout: 10))
  }

  @MainActor
  private func amountRow(_ label: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
  }

  @MainActor
  private func amountProbe(_ app: XCUIApplication) -> String? {
    pause(0.6)  // The probe looks on after lift.
    return element("qaAmountProbe", in: app).value as? String
  }

  @MainActor
  private func slide(_ row: XCUIElement, by offset: CGVector, holding seconds: TimeInterval = 0.6) {
    let start = row.coordinate(
      withNormalizedOffset: CGVector(dx: offset.dx < 0 ? 0.85 : 0.4, dy: 0.5))
    start.press(
      forDuration: seconds, thenDragTo: start.withOffset(offset), withVelocity: .default,
      thenHoldForDuration: 0.3)
  }
}
