import UIKit
import XCTest

/// Records QA tour steps into `QA_TOUR_DIR`: one PNG per step plus `manifest.json`.
/// Issues raised inside a step mark that step failed; the tour keeps going.
class TourCase: XCTestCase {
  enum Mode: String {
    case light, dark, night, ax5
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
  func launch(_ mode: Mode, night: String? = nil, arguments: [String] = []) {
    self.mode = mode
    app.terminate()
    app.launchArguments = ["-nightPalette", night ?? (mode == .night ? "on" : "off")] + arguments
    if mode == .ax5 {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    XCUIDevice.shared.appearance = mode == .dark ? .dark : .light
    app.launch()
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
    let scroll = app.scrollViews.firstMatch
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

  /// Simulator typing can drop a keystroke while the keyboard animates: wait for it, retry once.
  @MainActor
  func replace(_ field: XCUIElement, with text: String) {
    for _ in 0..<2 where field.value as? String != text {
      field.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
      let value = field.value as? String ?? ""
      if !value.isEmpty && value != field.placeholderValue {
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
      }
      field.typeText(text)
    }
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

  /// Makes the app inactive: app switcher (swipe up and hold), else Notification Center. `target` must vanish.
  @MainActor
  func coverApp(hiding target: XCUIElement) {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.998))
    let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    bottom.press(forDuration: 0.05, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 1)
    if target.waitForNonExistence(timeout: 5) { return }
    returnToApp()
    let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
    top.press(
      forDuration: 0.1,
      thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.9)))
    XCTAssertTrue(target.waitForNonExistence(timeout: 10), "Content visible while inactive")
  }

  @MainActor
  func returnToApp() {
    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(
      app.wait(for: .runningForeground, timeout: 10), "App did not return to foreground")
  }
}

extension TourCase {
  /// Blue stays below 8 on both the black night background and full-width night bands.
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
    defer { withExtendedLifetime(pixels) {} }
    let sample = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
    let red = sample[0]
    switch expected {
    case .light, .ax5: XCTAssertGreaterThan(red, 180, "Expected light background, red \(red)")
    case .dark: XCTAssertTrue((12...60).contains(red), "Expected dark background, red \(red)")
    case .night: XCTAssertLessThan(sample[2], 8, "Expected night background, blue \(sample[2])")
    }
  }
}
