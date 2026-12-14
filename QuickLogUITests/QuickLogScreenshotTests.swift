import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  @MainActor
  func testSyntheticQuickLog() throws {
    let app = try launchWithSyntheticJournal()
    app.terminate()

    app.launch()
    let lastBottle = app.staticTexts["lastBottle"]
    XCTAssertTrue(lastBottle.waitForExistence(timeout: 10))
    XCTAssertNotEqual(lastBottle.label, "Last bottle: none yet")
    let standardHeight = app.staticTexts["Quick log"].frame.height
    let light = try captureJournal(app, named: "quick-log-light", dark: false)

    app.terminate()
    app.launchArguments = [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
    let heading = app.staticTexts["Quick log"]
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(heading.frame.height, standardHeight)
    let accessibility = try captureJournal(app, named: "quick-log-accessibility", dark: false)
    app.buttons["logMixed"].tap()
    XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10))
    (light + accessibility).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogDark() throws {
    let app = try launchWithSyntheticJournal()
    app.terminate()
    app.launch()
    try captureJournal(app, named: "quick-log-dark", dark: true).forEach(add)
  }

  @MainActor
  private func launchWithSyntheticJournal() throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    seedJournal(app)
    return app
  }

  @MainActor
  private func seedJournal(_ app: XCUIApplication) {
    let scroll = app.scrollViews.firstMatch
    let logBottle = app.buttons["logBottle"]
    XCTAssertTrue(logBottle.waitForExistence(timeout: 10))
    // Both appearance runs and Xcode retries share the disposable synthetic simulator.
    if app.staticTexts["lastBottle"].label == "Last bottle: none yet" {
      logBottle.tap()
      XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10))
    }

    let stopNursing = app.buttons["stopNursing"]
    if !stopNursing.exists {
      let startNursing = app.buttons["startNursing"]
      reveal(startNursing, in: scroll)
      startNursing.tap()
      XCTAssertTrue(stopNursing.waitForExistence(timeout: 10))
    }

    let lastWet = lastWetDiaper(in: app)
    if !lastWet.exists {
      let wetDiaper = app.buttons["logWet"]
      reveal(wetDiaper, in: scroll)
      wetDiaper.tap()
      XCTAssertTrue(lastWet.waitForExistence(timeout: 10))
    }
  }

  @MainActor
  private func lastWetDiaper(in app: XCUIApplication) -> XCUIElement {
    app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Last diaper:", ", Wet")
    ).firstMatch
  }

  @MainActor
  private func reveal(_ element: XCUIElement, in scroll: XCUIElement) {
    for _ in 0..<8 where !visible(element, in: scroll) { scrollDown(scroll) }
    XCTAssertTrue(visible(element, in: scroll) && element.isHittable)
  }

  @MainActor
  private func visible(_ element: XCUIElement, in scroll: XCUIElement) -> Bool {
    guard element.exists else { return false }
    let frame = element.frame
    return !frame.isEmpty && scroll.frame.contains(frame)
  }

  @MainActor
  private func scrollDown(_ scroll: XCUIElement) {
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
  }

  @MainActor
  private func captureJournal(
    _ app: XCUIApplication, named name: String, dark: Bool
  ) throws -> [XCTAttachment] {
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    let scroll = app.scrollViews.firstMatch
    let texts = app.staticTexts
    var remaining =
      [
        texts["Quick log"], texts["Bottle"], texts["lastBottle"], texts["Nursing"],
        texts["Nursing, elapsed time"], texts["Diaper"], lastWetDiaper(in: app),
      ] + ["logBottle", "stopNursing", "logWet", "logDirty", "logMixed"].map { app.buttons[$0] }

    var attachments: [XCTAttachment] = []
    for page in 1...8 {
      if page > 1 { scrollDown(scroll) }
      attachments.append(try capture(named: String(format: "%@-%02d", name, page), dark: dark))
      remaining.removeAll { visible($0, in: scroll) }
      if remaining.isEmpty { return attachments }
    }
    XCTFail("\(name) did not show: \(remaining.map(\.debugDescription))")
    return []
  }

  @MainActor
  private func capture(named name: String, dark: Bool) throws -> XCTAttachment {
    let screenshot = XCUIScreen.main.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    // Sample the side gutter inside the app, away from text, controls and system chrome.
    let width = image.width / 100
    let height = image.height / 2
    let gutter = try XCTUnwrap(
      image.cropping(
        to: CGRect(x: width, y: image.height / 4, width: width, height: height)))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    pixels.draw(gutter, in: CGRect(x: 0, y: 0, width: width, height: height))
    let gray = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
    let stride = pixels.bytesPerRow
    var sum = 0
    for row in 0..<height {
      for column in 0..<width {
        sum += Int(gray[row * stride + column])
      }
    }
    let average = Double(sum) / Double(width * height)

    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    if dark {
      XCTAssertLessThan(average, 128, "\(name) has a light background")
    } else {
      XCTAssertGreaterThan(average, 128, "\(name) has a dark background")
    }
    return attachment
  }
}
