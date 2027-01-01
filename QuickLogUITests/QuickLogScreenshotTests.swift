import XCTest
import notify

final class QuickLogScreenshotTests: EvidenceTestCase {
  /// Only a real change of app state or text size shows it: the log, its scroll position or a typed amount is gone.
  @MainActor
  func testReturningKeepsContentAndScroll() throws {
    let app = try launchOnFreshSimulator(arguments: [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaDayLineFixture", "YES",
      "-qaInAppTimersOnly", "-qaTestDynamicType", "YES",
    ])
    let row = timelineRow("Bottle, 75 milliliters", in: app)
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: 10))
    XCTAssertFalse(row.exists && row.isHittable, "The row must need scrolling")
    for _ in 0..<6 where !app.canTap(row) {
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
    XCTAssertTrue(row.wait(for: \.frame, toEqual: place, timeout: 10), "Today lost its place")

    tapWhenEnabled(app.buttons["todayTab"])
    tapWhenEnabled(app.buttons["logBottle"])
    // The day's last bottle fills in 120: typing replaces it.
    enterAmount("75", in: app)
    leaveAndReturn(to: app)
    // While the keyboard is open the amount speaks no value, and a tap can miss while the drawer still moves.
    let heading = app.staticTexts["AMOUNT"].firstMatch
    let keyboard = app.keyboards.firstMatch
    var taps = 0
    repeat {
      XCTAssertTrue(settled(heading), "The drawer never rests")
      heading.tap()
      taps += 1
    } while !keyboard.waitForNonExistence(timeout: 5) && taps < 3
    let amount = element("amountValue", in: app)
    _ = amount.waitForValue("75 milliliters", timeout: 10)
    XCTAssertEqual(
      amount.exists ? amount.value as? String : nil, "75 milliliters",
      "The draft was lost. Keyboard open: \(keyboard.exists)")
    let size = "accessibility1"
    notify_post("com.kivarsha.changelog.qa-text-size.\(size)")
    XCTAssertTrue(element("qaProbe", in: app).waitForValue("size=\(size);"))
    let kept = element("amountValue", in: app)
    XCTAssertTrue(kept.waitForExistence(timeout: 10), "A new text size closed the drawer")
    XCTAssertEqual(kept.value as? String, "75 milliliters")
  }

  @MainActor
  private func leaveAndReturn(to app: XCUIApplication) {
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(
      app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
  }
}
