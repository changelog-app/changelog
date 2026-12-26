import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertScannerButtonSize(_ button: XCUIElement, in app: XCUIApplication) {
    let bar = app.navigationBars["Scan invite"]
    XCTAssertTrue(bar.waitForExistence(timeout: Self.busyTimeout))
    let sheet = bar.frame
    let frame = button.frame
    XCTAssertEqual(frame.minX - sheet.minX, 16, accuracy: 1, "\(button.identifier) left margin")
    XCTAssertEqual(sheet.maxX - frame.maxX, 16, accuracy: 1, "\(button.identifier) right margin")
    XCTAssertGreaterThanOrEqual(frame.height, 60, button.identifier)
  }

  @MainActor
  func testCaregiverScannerAX5Light() throws {
    let prompts = [
      ("explain", "caregiverCameraContinue", "Continue", "camera"),
      ("denied", "caregiverCameraSettings", "Open Settings", "denied"),
    ]
    for (state, id, label, shot) in prompts {
      let app = try openCaregivers(
        .light, role: "join",
        extra: [
          "-qaCamera", state, "-UIPreferredContentSizeCategoryName",
          UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ])
      let probe = app.descendants(matching: .any).matching(identifier: "qaProbe")
        .matching(NSPredicate(format: "value CONTAINS %@", "ax5=true")).firstMatch
      XCTAssertTrue(probe.waitForExistence(timeout: Self.busyTimeout))
      let join = app.buttons["caregiverJoin"]
      let caregiverScroll = app.scrollViews.containing(.button, identifier: "caregiverJoin")
      revealLogSheetControl(join, in: caregiverScroll.firstMatch)
      tapWhenEnabled(join)

      let button = app.buttons[id]
      waitForLabel(button, label, in: app)
      let scroll = app.scrollViews.containing(.button, identifier: id).firstMatch
      if scroll.exists {
        for _ in 0..<5 where button.frame.maxY > scroll.frame.maxY {
          drag(scroll, from: 0.75, to: 0.35)
        }
        XCTAssertTrue(scroll.frame.contains(button.frame))
      }
      XCTAssertTrue(settled(button))
      XCTAssertTrue(button.isHittable)
      add(try capture(app, scroll: app, named: "caregiver-ax-\(shot)", palette: .light))
      assertScannerButtonSize(button, in: app)
      app.terminate()
    }
  }
}
