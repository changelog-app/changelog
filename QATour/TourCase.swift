import UIKit
import XCTest

/// Records QA tour steps into `QA_TOUR_DIR`: one PNG per step plus `manifest.json`.
/// Issues raised inside a step mark that step failed; the tour keeps going.
class TourCase: XCTestCase {
  enum Mode: String {
    case light, dark, ax5
  }

  struct Step: Codable {
    let id: String
    let flow: String
    let mode: String
    var status = "pass"
    var failures: [String] = []
    var note: String?
    var audit: [String] = []
    var seconds = 0.0
    var screenshot: String?
  }

  /// Feature not shipped: the step records `skipped`.
  struct Skip: Error {
    let reason: String
  }

  /// Feature shipped without tour steps: the step records `uncovered`.
  struct Uncovered: Error {
    let reason: String
  }

  private struct Manifest: Codable {
    var version = 1
    var commit = ""
    var device = ""
    var started = Date()
    var steps: [Step] = []
  }

  var app: XCUIApplication!
  private(set) var mode = Mode.light
  private var output: URL?
  private var manifest = Manifest()
  private var current: Int?

  override func record(_ issue: XCTIssue) {
    guard let current else { return super.record(issue) }
    manifest.steps[current].status = "fail"
    manifest.steps[current].failures.append(issue.compactDescription)
    // An XCTest assertion can end the run mid-step (run 50453610407: light, dark and night stopped at the
    // bottle step since at least 2026-12-16 and still "passed"); keep the failing step on disk.
    save()
  }

  /// One run per mode (the script sets simulator appearance first); steps append to one manifest.
  @MainActor
  func startTour() throws -> Mode {
    let env = ProcessInfo.processInfo.environment
    let directory = env["QA_TOUR_DIR"] ?? ""
    try XCTSkipIf(directory.isEmpty, "QA tour runs only in the qa-tour CI job.")
    let output = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    self.output = output
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let data = try? Data(contentsOf: output.appending(path: "manifest.json")) {
      manifest = try decoder.decode(Manifest.self, from: data)
    } else {
      manifest = Manifest(commit: env["QA_TOUR_COMMIT"] ?? "", device: env["QA_TOUR_DEVICE"] ?? "")
    }
    continueAfterFailure = true
    app = XCUIApplication()
    return Mode(rawValue: env["QA_TOUR_MODE"] ?? "") ?? .light
  }

  @MainActor
  func finishTour() {
    XCTAssertFalse(manifest.steps.isEmpty, "QA tour recorded no steps")
  }

  @MainActor
  func launch(_ mode: Mode, arguments: [String] = []) {
    self.mode = mode
    app.terminate()
    app.launchArguments = ["-qaAppearanceHour", "12"] + arguments
    if mode == .ax5 {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    XCUIDevice.shared.appearance = mode == .dark ? .dark : .light
    app.launchOnToday()
  }

  /// Runs one step, then saves its screenshot, accessibility audit and timing.
  @MainActor
  func step(
    _ id: String, flow: String, audit: Bool = true,
    restore: @MainActor () -> Void = {}, _ body: @MainActor () throws -> Void
  ) {
    let index = manifest.steps.count
    manifest.steps.append(Step(id: id, flow: flow, mode: mode.rawValue))
    current = index
    let started = Date()
    do {
      try body()
    } catch let skip as Skip {
      manifest.steps[index].status = "skipped"
      manifest.steps[index].note = skip.reason
    } catch let gap as Uncovered {
      manifest.steps[index].status = "uncovered"
      manifest.steps[index].note = gap.reason
    } catch {
      manifest.steps[index].status = "fail"
      manifest.steps[index].failures.append(String(describing: error))
    }
    manifest.steps[index].seconds = (Date().timeIntervalSince(started) * 100).rounded() / 100
    if manifest.steps[index].status == "pass" || manifest.steps[index].status == "fail" {
      capture(index, audit: audit)
    }
    restore()
    current = nil
    save()
  }

  @MainActor
  private func capture(_ index: Int, audit: Bool) {
    guard let output else { return }
    let name =
      "\(String(format: "%03d", index + 1))-\(mode.rawValue)-\(manifest.steps[index].id).png"
    do {
      try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appending(path: name))
      manifest.steps[index].screenshot = name
    } catch {
      XCTFail("Screenshot not saved: \(error.localizedDescription)")
    }
    // Debug run 50446561699: an audit over an open alert or action sheet dismissed it and the
    // Settings sheet below, so every caregiver dialog's Cancel step failed and its trigger search
    // cost ~80 s. Audit screens, not system dialogs.
    let dialog = app.alerts.firstMatch.exists || app.sheets.firstMatch.exists
    guard audit, app.state == .runningForeground, !dialog else { return }
    var issues: [String] = []
    do {
      try app.performAccessibilityAudit { issue in
        let target = issue.element.map { $0.identifier.isEmpty ? $0.label : $0.identifier } ?? ""
        issues.append(
          target.isEmpty ? issue.compactDescription : "\(issue.compactDescription) (\(target))")
        return true
      }
    } catch {
      issues.append("Audit failed: \(error.localizedDescription)")
    }
    manifest.steps[index].audit = issues
  }

  private func save() {
    guard let output else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
      try encoder.encode(manifest).write(to: output.appending(path: "manifest.json"))
    } catch {
      XCTFail("Manifest not saved: \(error.localizedDescription)")
    }
  }

  @MainActor
  func element(_ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  /// Scrolls until the element is hittable (AX sizes put controls inside the scroll view), then taps it.
  @MainActor
  func press(_ target: XCUIElement) {
    let scroll = app.journalScroll
    for _ in 0..<6 where !(target.exists && target.isHittable) { drag(scroll, from: 0.7, to: 0.3) }
    for _ in 0..<12 where !(target.exists && target.isHittable) { drag(scroll, from: 0.3, to: 0.7) }
    target.tap()
  }

  @MainActor
  func drag(_ scroll: XCUIElement, from startY: CGFloat, to endY: CGFloat) {
    // A drag on a missing element asserts in XCPointerEventPath and ends the whole tour.
    guard scroll.exists else { return XCTFail("No \(scroll) to scroll") }
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  func replace(_ field: XCUIElement, with text: String) {
    app.replaceText(in: field, with: text)
  }

  @MainActor
  func text(startingWith prefix: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
      .firstMatch
  }

  @MainActor
  func assertSaved(_ title: String) {
    let banner = app.staticTexts.matching(identifier: "savedBanner")
      .matching(NSPredicate(format: "label == %@", title)).firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 10), "Missing banner: \(title)")
  }

}

extension XCUIApplication {
  /// Simulator typing can drop a keystroke while the keyboard animates: wait for it, retry once.
  @MainActor
  func replaceText(in field: XCUIElement, with text: String) {
    for _ in 0..<2 where field.value as? String != text {
      field.tap()
      _ = keyboards.firstMatch.waitForExistence(timeout: 5)
      let value = field.value as? String ?? ""
      if !value.isEmpty && value != field.placeholderValue {
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
      }
      field.typeText(text)
    }
  }

  /// Bottle and Pump sheets: replaces what the sheet filled in.
  @MainActor
  func enterAmount(_ text: String, field id: String = "bottleAmount") {
    let amount = descendants(matching: .any).matching(identifier: "amountValue").firstMatch
    _ = amount.waitForExistence(timeout: 10)
    _ = amount.wait(for: \.isEnabled, toEqual: true, timeout: 10)
    amount.tap()
    let field = textFields[id]
    XCTAssertTrue(field.waitForExistence(timeout: 5), "Amount field did not open")
    typeOverSelection(text, in: field)
    endTyping(at: "AMOUNT")
  }

  /// The tap that opened the field selected its number: another tap would place the caret.
  @MainActor
  func typeOverSelection(_ text: String, in field: XCUIElement) {
    XCTAssertTrue(keyboards.firstMatch.waitForExistence(timeout: 5), "Keyboard did not open")
    field.typeText(text)
  }

  @MainActor
  func endTyping(at heading: String) {
    staticTexts[heading].firstMatch.tap()
    XCTAssertTrue(keyboards.firstMatch.waitForNonExistence(timeout: 5), "Keyboard stayed open")
  }

  /// A second tap on the chosen milk removes it.
  @MainActor
  func chooseMilk(_ name: String) {
    let milk = buttons[name]
    XCTAssertTrue(milk.waitForExistence(timeout: 10), "No \(name) button")
    if !milk.isSelected { milk.tap() }
  }
}

extension TourCase {
  /// Samples the left gutter (x 2–10 pt, mid-screen). Its sRGB red channel tells light and dark apart.
  @MainActor
  func assertPalette(_ expected: Mode) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let scale = CGFloat(image.width) / app.frame.width
    let strip = CGRect(
      x: 2 * scale, y: CGFloat(image.height) / 2, width: 8 * scale, height: 8 * scale)
    let gutter = try XCTUnwrap(image.cropping(to: strip.integral))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.draw(gutter, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let red = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self).pointee
    switch expected {
    case .light, .ax5: XCTAssertGreaterThan(red, 180, "Expected light background, red \(red)")
    case .dark: XCTAssertTrue((12...60).contains(red), "Expected dark background, red \(red)")
    }
  }
}
