import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  @MainActor
  func testSyntheticQuickLog() throws {
    let app = try launchWithSyntheticJournal(appearance: .light)
    app.terminate()
    XCUIDevice.shared.appearance = .light
    app.launch()
    let heading = app.staticTexts["Quick log"]
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    let standardHeight = heading.frame.height
    let light = try captureJournal(app, named: "quick-log-light", dark: false)

    app.terminate()
    app.launchArguments = [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    XCUIDevice.shared.appearance = .light
    app.launch()
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(heading.frame.height, standardHeight)
    let accessibility = try captureJournal(app, named: "quick-log-ax", dark: false)
    app.buttons["logMixed"].tap()
    XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10))
    (light + accessibility).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogDark() throws {
    let app = try launchWithSyntheticJournal(appearance: .dark)
    app.terminate()
    XCUIDevice.shared.appearance = .dark
    app.launch()
    try captureJournal(app, named: "quick-log-dark", dark: true).forEach(add)
  }

  @MainActor
  private func launchWithSyntheticJournal(
    appearance: XCUIDevice.Appearance
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    XCUIDevice.shared.appearance = appearance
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
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
    // Hold at the end of the drag to prevent momentum before measuring or capturing.
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  private func captureJournal(
    _ app: XCUIApplication, named name: String, dark: Bool
  ) throws -> [XCTAttachment] {
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    let scroll = app.scrollViews.firstMatch
    let texts = app.staticTexts
    let lastBottle = texts["lastBottle"].label
    XCTAssertTrue(lastBottle.hasPrefix("Last bottle:"))
    XCTAssertNotEqual(lastBottle, "Last bottle: none yet")
    XCTAssertTrue(app.buttons["stopNursing"].exists)
    XCTAssertTrue(lastWetDiaper(in: app).exists)
    let bottom = app.buttons["logMixed"]
    var remaining =
      [
        texts["Quick log"], texts["Bottle"], texts["lastBottle"], texts["Nursing"],
        texts["Nursing, elapsed time"], texts["Diaper"], lastWetDiaper(in: app),
      ] + ["logBottle", "stopNursing", "logWet", "logDirty", "logMixed"].map { app.buttons[$0] }

    var attachments: [XCTAttachment] = []
    for page in 1...8 {
      attachments.append(try capture(app, scroll: scroll, named: "\(name)-\(page)", dark: dark))
      remaining.removeAll { visible($0, in: scroll) }
      let frame = bottom.frame
      scrollDown(scroll)
      let settledFrame = settledFrame(of: bottom)
      if visible(bottom, in: scroll) && settledFrame == frame {
        XCTAssertTrue(
          remaining.isEmpty, "\(name) did not show: \(remaining.map(\.debugDescription))")
        return attachments
      }
    }
    XCTFail("\(name) did not reach the bottom in eight parts")
    return []
  }

  @MainActor
  private func settledFrame(of element: XCUIElement) -> CGRect {
    var previous = element.frame
    for _ in 0..<5 {
      RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
      let current = element.frame
      if current == previous { return current }
      previous = current
    }
    XCTFail("Quick Log scroll did not settle")
    return previous
  }

  @MainActor
  private func capture(
    _ app: XCUIApplication, scroll: XCUIElement, named name: String, dark: Bool
  ) throws -> XCTAttachment {
    let screenshot = app.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let window = app.frame
    let viewport = scroll.frame.intersection(window)
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    // Sample x=2–10 pt, below the top safe area and above the version footer.
    let strip = CGRect(
      x: 2 * scaleX, y: (viewport.minY - window.minY) * scaleY,
      width: 8 * scaleX, height: viewport.height * scaleY)
    let gutter = try XCTUnwrap(image.cropping(to: strip.integral))
    let width = gutter.width
    let height = gutter.height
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
    let average = Double(sum) / (255 * Double(width * height))

    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    if dark {
      XCTAssertLessThan(average, 0.3, "\(name) has a light background")
    } else {
      XCTAssertGreaterThan(average, 0.7, "\(name) has a dark background")
    }
    return attachment
  }
}
