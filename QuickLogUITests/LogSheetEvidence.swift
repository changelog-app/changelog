import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureLogSheets(_ palette: Palette, ax5: Bool = false) throws -> [XCTAttachment] {
    var arguments = [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T14:26",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    if ax5 {
      arguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    let app = try launchOnFreshSimulator(palette, arguments: arguments)
    let mode = ax5 ? (palette == .dark ? "dark-ax" : "ax") : palette.rawValue
    let toolbar = app.buttons["logAnything"]
    let picker = app.buttons["logPicker.bottle"]
    var shots: [XCTAttachment] = []

    func captureScreen(_ screen: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "log-sheets-\(mode)-\(screen)"
      shot.lifetime = .keepAlways
      shots.append(shot)
    }

    XCTAssertTrue(toolbar.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    if !ax5 { captureScreen("toolbar") }
    tapWhenEnabled(toolbar)
    XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    captureScreen("picker")

    if ax5 {
      captureAXLogSheet(app, captureScreen: captureScreen)
    } else {
      captureStandardLogSheets(app, captureScreen: captureScreen)
      captureLogMenus(app, captureScreen: captureScreen)
    }
    return shots
  }

  @MainActor
  private func captureAXLogSheet(
    _ app: XCUIApplication, captureScreen: @MainActor (String) -> Void
  ) {
    let diaper = app.buttons["logPicker.diaper"]
    let pickerScroll = app.scrollViews.containing(.button, identifier: "logPicker.bottle")
    revealLogSheetControl(diaper, in: pickerScroll.firstMatch)
    tapWhenEnabled(diaper)
    let earlier = app.buttons["whenEarlier"]
    let sheet = app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    revealLogSheetControl(earlier, in: sheet)
    for _ in 0..<3 { tapWhenEnabled(earlier) }
    captureScreen("diaper-stepper")
  }

  @MainActor
  private func captureStandardLogSheets(
    _ app: XCUIApplication, captureScreen: @MainActor (String) -> Void
  ) {
    let when = element("whenStepper", in: app)
    let earlier = app.buttons["whenEarlier"]
    let sheet = app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    let screens = [
      ("bottle", "bottle", "saveBottle"), ("diaper", "diaper", "saveDiaper"),
      ("nursing", "nursing-start", "startNursing"), ("pump", "pump-start", "startPump"),
    ]
    for (kind, screen, primary) in screens {
      let bar = app.navigationBars[kind.capitalized]
      if kind != "bottle" { tapWhenEnabled(app.buttons["logAnything"]) }
      tapWhenEnabled(app.buttons["logPicker.\(kind)"])
      if kind == "diaper" { tapWhenEnabled(app.buttons["Mixed"]) }
      if kind == "nursing" { tapWhenEnabled(app.buttons["Both"]) }
      revealLogSheetControl(when, in: sheet)
      assertLogPrimarySize(app.buttons[primary], in: bar, relativeTo: earlier)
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
        assertLogPrimarySize(app.buttons["savePump"], in: bar, relativeTo: earlier)
        captureScreen("pump-past")
      }
      tapWhenEnabled(cancel)
      XCTAssertTrue(cancel.waitForNonExistence(timeout: Self.busyTimeout))
    }
  }

  @MainActor
  private func assertLogPrimarySize(
    _ button: XCUIElement, in bar: XCUIElement, relativeTo step: XCUIElement
  ) {
    XCTAssertTrue(button.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(bar.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(step.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(button))
    // XCTest reports presented frames. The 56 pt time step shares the sheet's scale.
    let scale = step.frame.height / 56
    guard scale > 0 else { return XCTFail("Missing time step frame for \(button.identifier)") }
    let frame = button.frame
    let sheet = bar.frame
    XCTAssertEqual((frame.minX - sheet.minX) / scale, 16, accuracy: 1, button.identifier)
    XCTAssertEqual((sheet.maxX - frame.maxX) / scale, 16, accuracy: 1, button.identifier)
    XCTAssertEqual(frame.height / scale, 60, accuracy: 1, button.identifier)
  }

  @MainActor
  private func captureLogMenus(
    _ app: XCUIApplication, captureScreen: @MainActor (String) -> Void
  ) {
    for (kind, titles) in [
      ("Diaper", ["Wet", "Dirty", "Mixed"]), ("Nursing", ["Left", "Right", "Both", "No side"]),
    ] {
      let button = app.buttons["log\(kind)"]
      let earlier = app.buttons["Earlier…"]
      for _ in 0..<3 {
        if earlier.exists { break }
        tapWhenEnabled(button)
        if earlier.waitForExistence(timeout: 5) { break }
      }
      XCTAssertTrue(settled(earlier))
      for title in titles { XCTAssertTrue(app.buttons[title].isHittable, title) }
      captureScreen("menu-\(kind.lowercased())")
      tapWhenEnabled(earlier)
      let cancel = app.buttons["Cancel"].firstMatch
      tapWhenEnabled(cancel)
      XCTAssertTrue(cancel.waitForNonExistence(timeout: Self.busyTimeout))
    }
  }

  @MainActor
  func revealLogSheetControl(_ control: XCUIElement, in scroll: XCUIElement) {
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
