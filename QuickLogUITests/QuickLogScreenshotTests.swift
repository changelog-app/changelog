import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  @MainActor
  func testSyntheticQuickLog() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let originalAppearance = device.appearance
    defer { device.appearance = originalAppearance }
    device.appearance = .light
    let app = XCUIApplication()
    app.launchArguments = ["-AppleInterfaceStyle", "Light"]
    app.launch()

    let logBottle = app.buttons["logBottle"]
    XCTAssertTrue(logBottle.waitForExistence(timeout: 10))
    let lastBottle = app.staticTexts["lastBottle"]
    let emptyBottle = lastBottle.label
    XCTAssertEqual(emptyBottle, "Last bottle: none yet")
    logBottle.tap()
    XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10))
    XCTAssertEqual(device.appearance, .light)
    capture(app, named: "quick-log-light")

    app.terminate()
    device.appearance = .dark
    app.launchArguments = ["-AppleInterfaceStyle", "Dark"]
    app.launch()
    XCTAssertTrue(lastBottle.waitForExistence(timeout: 10))
    XCTAssertTrue(lastBottle.label.hasPrefix("Last bottle:"))
    XCTAssertNotEqual(lastBottle.label, emptyBottle)
    XCTAssertEqual(device.appearance, .dark)
    capture(app, named: "quick-log-dark")

    tryLoggingAtLargestTextSize(app)
  }

  @MainActor
  private func tryLoggingAtLargestTextSize(_ app: XCUIApplication) {
    let heading = app.staticTexts["Quick log"]
    let standardHeight = heading.frame.height
    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(heading.frame.height, standardHeight)
    let wetDiaper = app.buttons["logWet"]
    for _ in 0..<6 where !wetDiaper.isHittable { app.swipeUp() }
    XCTAssertTrue(wetDiaper.isHittable)
    wetDiaper.tap()
    XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10))
  }

  @MainActor
  private func capture(_ app: XCUIApplication, named name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
