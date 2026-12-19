import XCTest

final class FeedTimerTour: XCTestCase {
  @MainActor
  func testExpandedIsland() async throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["FRESH_TIMER_SIMULATOR"] == "1", "Requires the disposable screens simulator.")
    let output = URL(fileURLWithPath: try XCTUnwrap(env["TIMER_SHOTS"]), isDirectory: true)
    continueAfterFailure = false
    let app = XCUIApplication()
    let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-nightPalette", "off",
    ]
    app.launch()
    let start = app.buttons["logNursing"]
    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(
      app.staticTexts["Nothing here yet. Your first entry starts the day."].waitForExistence(
        timeout: 30))
    XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 30))
    start.tap()
    let noSide = app.buttons["No side"]
    XCTAssertTrue(noSide.waitForExistence(timeout: 10))
    noSide.tap()
    allowTimerIfPrompted(on: board)
    XCTAssertTrue(stop.waitForExistence(timeout: 30))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(board.wait(for: .runningForeground, timeout: 10))
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "dark" ? .dark : .light
      try await captureIsland(on: board, to: output.appending(path: "\(mode)-live-island.png"))
    }
    // Keep the activity running. The host locks and wakes this same simulator.
  }

  @MainActor
  private func captureIsland(on board: XCUIApplication, to url: URL) async throws {
    let capsule = board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.033))
    let expanded = board.descendants(matching: .any).matching(identifier: "feedTimerExpanded")
      .firstMatch
    for _ in 0..<3 where !expanded.exists {
      allowTimerIfPrompted(on: board)
      capsule.press(forDuration: 1)
      if expanded.waitForExistence(timeout: 3) { break }
    }
    XCTAssertTrue(expanded.exists, "Missing expanded timer in SpringBoard.")
    XCTAssertLessThan(expanded.frame.midY, board.frame.height / 3)
    var previous: String?
    for _ in 0..<10 {
      let reading = "\(expanded.label) \(expanded.value as? String ?? "")"
      if reading.contains("Feeding"), reading.contains(where: \.isNumber) {
        if let previous, previous != reading {
          try XCUIScreen.main.screenshot().pngRepresentation.write(
            to: url, options: .withoutOverwriting)
          return
        }
        previous = reading
      }
      try await Task.sleep(for: .seconds(1))
    }
    XCTFail("Expanded Island did not expose a running Feeding timer.")
  }

  @MainActor
  private func allowTimerIfPrompted(on board: XCUIApplication) {
    let title = NSPredicate(
      format: "label CONTAINS[c] 'Live Activit' AND label CONTAINS[c] 'Changelog'")
    let prompt = board.descendants(matching: .any).matching(title).firstMatch
    guard prompt.waitForExistence(timeout: 2) else { return }
    let buttons = board.buttons.matching(
      NSPredicate(format: "label IN %@", ["Allow", "Always Allow"]))
    if buttons.count == 1, buttons.firstMatch.isHittable { buttons.firstMatch.tap() }
  }
}
