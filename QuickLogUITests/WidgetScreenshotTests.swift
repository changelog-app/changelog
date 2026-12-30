import UIKit
import XCTest

final class WidgetScreenshotTests: EvidenceTestCase {
  /// Pictures: designs start from the real faces, and only a running app draws them on a phone's screen. What the faces
  /// say, fit and hide is unit tested (`WidgetFaceLayoutTests`, `CareWidgetRedactionTests`). Only here: the Live
  /// Activity's card lost its Stop or Switch button.
  @MainActor
  func testWidgetBoards() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    for mode in ["light", "dark"] {
      for state in ["idle", "running"] {
        open(app, widgetFaceArguments(state, mode: mode))
        for size in HomeSize.allCases {
          let size = size.rawValue
          attach("widget-\(size)", as: "widget-face-\(size)-\(state)-\(mode)", in: app)
        }
      }
      open(app, lockWidgetArguments(mode: mode, composition: "gallery"))
      attach("widget-lock-gallery", as: "widget-face-lock-gallery-\(mode)", in: app)
      open(app, ["-qaLiveActivity", "lock", "-qaWidgetAppearance", mode])
      attach("live-activity-board", as: "live-activity-lock-\(mode)", in: app)
      for label in ["Stop nursing", "Switch side"] {
        XCTAssertTrue(app.buttons[label].firstMatch.exists, "\(label) is no button")
      }
    }
  }

  @MainActor
  private func open(_ app: XCUIApplication, _ arguments: [String]) {
    app.terminate()
    app.launchArguments =
      ["-qaJournal", UUID().uuidString] + QuickLogScreenshotTests.english + arguments
    app.launch()
  }

  @MainActor
  private func attach(_ id: String, as name: String, in app: XCUIApplication) {
    let face = element(id, in: app)
    XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout), name)
    let attachment = XCTAttachment(screenshot: face.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Only iOS's own editor and Home Screen show it: the installed widget has other buttons than the parent picked, or a
  /// tap does nothing, logs twice or logs the wrong thing. Runs last and once: a retry finds the widget already placed.
  @MainActor
  func testQuickLogEditor() throws {
    // The app's own journal: only that one reaches the installed widget.
    let app = try launchOnFreshSimulator()
    XCTAssertTrue(
      app.staticTexts[XCUIApplication.emptyLog].waitForExistence(timeout: Self.busyTimeout))
    XCUIDevice.shared.press(.home)
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let widget = try installQuickLog(on: springboard)
    let page = try homeWidgetPage(on: springboard)

    // No bottle to repeat yet: the button opens the drawer.
    tapWhenEnabled(widget.buttons["Log bottle"])
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: Self.busyTimeout))
    let save = app.buttons["saveBottle"]
    XCTAssertTrue(save.waitForExistence(timeout: Self.busyTimeout), "The first tap does nothing")
    enterAmount("120", in: app)
    tapWhenEnabled(save)
    XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout))
    logDiaper("wet", in: app)
    waitForBannerToClear(app)
    app.showEntries()
    let rows = app.buttons.matching(identifier: "timelineRow")
    let newest = rows.firstMatch.label
    XCTAssertFalse(newest.hasPrefix("Bottle"), newest)

    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(page, on: springboard)
    tapBottleOnce(on: widget)
    app.activate()
    let saved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label BEGINSWITH %@", "Bottle, 120"), object: rows.firstMatch)
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: Self.busyTimeout), .completed)
    XCTAssertEqual(rows.element(boundBy: 1).label, newest, "One tap saved more than one bottle")
  }
}
