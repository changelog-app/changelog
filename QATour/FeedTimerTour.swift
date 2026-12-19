import Vision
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
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-nightPalette", "off", "-qaTimerCapture",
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
    let active = app.staticTexts.matching(identifier: "qaTimerStatus")
      .matching(NSPredicate(format: "value == %@", "active")).firstMatch
    XCTAssertTrue(
      active.waitForExistence(timeout: 30), "ActivityKit did not start the saved feed timer.")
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
    for _ in 0..<3 {
      allowTimerIfPrompted(on: board)
      var previous = try islandSeconds(in: XCUIScreen.main.screenshot())
      if previous == nil { capsule.press(forDuration: 1) }
      for _ in 0..<5 {
        let shot = XCUIScreen.main.screenshot()
        if let seconds = try islandSeconds(in: shot) {
          if let previous, seconds > previous {
            try shot.pngRepresentation.write(to: url, options: .withoutOverwriting)
            return
          }
          previous = seconds
        }
        try await Task.sleep(for: .seconds(1))
      }
    }
    XCTFail("Expanded Island did not show Feeding and an advancing elapsed time.")
  }

  @MainActor
  private func islandSeconds(in shot: XCUIScreenshot) throws -> Int? {
    let request = VNRecognizeTextRequest()
    // Expanded Island content sits below the status clock in the upper third of SpringBoard.
    request.regionOfInterest = CGRect(x: 0, y: 0.67, width: 1, height: 0.29)
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(shot.image.cgImage)).perform([request])
    let lines = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
      .compactMap { $0.topCandidates(1).first?.string }
    return Self.elapsedSeconds(in: lines)
  }

  private static func elapsedSeconds(in lines: [String]) -> Int? {
    guard let label = lines.firstIndex(where: { $0.split(separator: " ").contains("Feeding") })
    else { return nil }
    for word in lines[label...].joined(separator: " ").split(whereSeparator: \.isWhitespace) {
      guard let time = word.wholeMatch(of: /([0-9]{1,3}):([0-5][0-9])/),
        let minutes = Int(time.1), let seconds = Int(time.2)
      else { continue }
      return minutes * 60 + seconds
    }
    return nil
  }

  func testIslandReadingRequiresFeedLabelAndElapsedTime() {
    XCTAssertNil(Self.elapsedSeconds(in: ["9:41", "Feeding"]))
    XCTAssertNil(Self.elapsedSeconds(in: ["0:17"]))
    XCTAssertNil(Self.elapsedSeconds(in: ["Feeding", "0:71"]))
    XCTAssertEqual(Self.elapsedSeconds(in: ["Feeding", "0:17"]), 17)
    XCTAssertEqual(Self.elapsedSeconds(in: ["Feeding 1:02"]), 62)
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
