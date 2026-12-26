import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureLogSheets(_ palette: Palette) throws -> [XCTAttachment] {
    let arguments = [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T14:26",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    let app = try launchOnFreshSimulator(palette, arguments: arguments)
    let toolbar = app.buttons["logAnything"]
    let picker = app.buttons["logPicker.bottle"]
    var shots: [XCTAttachment] = []

    func captureScreen(_ screen: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "log-sheets-\(palette.rawValue)-\(screen)"
      shot.lifetime = .keepAlways
      shots.append(shot)
    }

    XCTAssertTrue(toolbar.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    captureScreen("toolbar")
    tapWhenEnabled(toolbar)
    XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    captureScreen("picker")

    captureStandardLogSheets(app, captureScreen: captureScreen)
    return shots
  }

  @MainActor
  private func captureStandardLogSheets(
    _ app: XCUIApplication, captureScreen: @MainActor (String) -> Void
  ) {
    let when = element("whenStepper", in: app)
    let sheet = app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    let screens = [
      ("bottle", "bottle"), ("diaper", "diaper"), ("nursing", "nursing-start"),
      ("pump", "pump-start"),
    ]
    for (kind, screen) in screens {
      if kind != "bottle" { tapWhenEnabled(app.buttons["logAnything"]) }
      tapWhenEnabled(app.buttons["logPicker.\(kind)"])
      revealLogSheetControl(when, in: sheet)
      captureScreen(screen)
      if kind == "bottle" {
        for _ in 0..<3 { tapWhenEnabled(app.buttons["whenEarlier"]) }
        tapWhenEnabled(when)
        revealLogSheetControl(app.pickerWheels.firstMatch, in: sheet)
        captureScreen("wheel")
      }
      if kind == "pump" {
        tapWhenEnabled(app.buttons["Past pump"])
        XCTAssertTrue(when.wait(for: \.label, toEqual: "Ended", timeout: Self.busyTimeout))
        revealLogSheetControl(when, in: sheet)
        captureScreen("pump-past")
      }
      tapWhenEnabled(cancel)
      XCTAssertTrue(cancel.waitForNonExistence(timeout: Self.busyTimeout))
    }
  }

  @MainActor
  private func revealLogSheetControl(_ control: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(control.waitForExistence(timeout: Self.busyTimeout))
    guard !control.isHittable else { return }
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<5 where !control.isHittable {
      let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7))
      let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3))
      start.press(forDuration: 0.05, thenDragTo: end)
    }
    XCTAssertTrue(control.isHittable, "\(control) is offscreen")
  }
}
