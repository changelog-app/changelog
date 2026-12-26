import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertScannerButtonSize(_ button: XCUIElement, in app: XCUIApplication) {
    assertScannerButtonSize(scannerButtonFrames(button, in: app), id: button.identifier)
  }

  @MainActor
  private func scannerButtonFrames(_ button: XCUIElement, in app: XCUIApplication) -> (
    button: CGRect, sheet: CGRect
  ) {
    let bar = app.navigationBars["Scan invite"]
    XCTAssertTrue(bar.waitForExistence(timeout: Self.busyTimeout))
    return (button.frame, bar.frame)
  }

  private func assertScannerButtonSize(_ frames: (button: CGRect, sheet: CGRect), id: String) {
    XCTAssertEqual(frames.button.minX - frames.sheet.minX, 16, accuracy: 1, "\(id) left margin")
    XCTAssertEqual(frames.sheet.maxX - frames.button.maxX, 16, accuracy: 1, "\(id) right margin")
    XCTAssertGreaterThanOrEqual(frames.button.height, 60, id)
  }

  @MainActor
  func testCaregiverScannerAX5Light() throws {
    let prompts = [
      ("explain", "caregiverCameraContinue", "Continue", "camera"),
      ("denied", "caregiverCameraSettings", "Open Settings", "denied"),
    ]
    let measurements = try prompts.map { state, id, label, shot in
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
      }
      XCTAssertTrue(settled(button))
      XCTAssertTrue(button.isHittable)
      add(try capture(app, scroll: app, named: "caregiver-ax-\(shot)", palette: .light))
      let frames = scannerButtonFrames(button, in: app)
      let viewport = scroll.exists ? scroll.frame : nil
      app.terminate()
      return (id, frames, viewport)
    }
    continueAfterFailure = true
    for (id, frames, viewport) in measurements {
      assertScannerButtonSize(frames, id: id)
      XCTAssertTrue(
        viewport?.contains(frames.button) == true, "\(id) missing or clipped by scanner scroll view"
      )
    }
  }
}
