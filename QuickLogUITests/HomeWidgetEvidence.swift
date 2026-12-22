import UIKit
import Vision
import XCTest

private struct HomeWidgetFailure: Error, CustomStringConvertible {
  let description: String
}

@MainActor
extension XCTestCase {
  func captureCareTimeHeads(in app: XCUIApplication) throws {
    for mode in ["light", "dark"] {
      for (state, feed, diaper) in [
        ("short", "45 minutes ago", "12 minutes ago"),
        ("long", "12 hours 59 minutes ago", "12 hours 59 minutes ago"),
      ] {
        launchCareTimesBoard(app, state: state, mode: mode)
        for size in ["small", "medium", "large", "rectangular"] {
          let face = careTimesElement(app, size)
          let labels =
            [face.label] + face.descendants(matching: .any).allElementsBoundByIndex.map(\.label)
          XCTAssertTrue(
            labels.contains { $0.contains("Last feed") && $0.contains(feed) }, "\(size): \(labels)")
          XCTAssertTrue(
            labels.contains { $0.contains("Last diaper") && $0.contains(diaper) },
            "\(size): \(labels)")
        }
        let board = careTimesElement(app, "board")
        let attachment = XCTAttachment(screenshot: board.screenshot())
        attachment.name = "widget-care-times-\(state)-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
    try checkCareTimesFit(in: app)
  }

  private func launchCareTimesBoard(_ app: XCUIApplication, state: String, mode: String) {
    app.terminate()
    app.launchArguments =
      ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
      + widgetFaceArguments("idle", mode: mode) + ["-qaCareTimesBoard", state]
    app.launch()
  }

  private func careTimesElement(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    let element = app.descendants(matching: .any)
      .matching(identifier: "care-times-\(id)").firstMatch
    XCTAssertTrue(element.waitForExistence(timeout: 30), id)
    return element
  }

  private func checkCareTimesFit(in app: XCUIApplication) throws {
    launchCareTimesBoard(app, state: "fit", mode: "light")
    var widths: [String: CGFloat] = [:]
    for (id, feed, diaper) in [
      ("full", "12h59m", "45m"), ("scaled", "12h59m", "45m"), ("hours", "12h", "45m"),
      ("swapped", "45m", "12h"), ("status", "justnow", "notlogged"),
    ] {
      let face = careTimesElement(app, id)
      let image = try XCTUnwrap(face.screenshot().image.cgImage)
      let scale = CGFloat(image.width) / face.frame.width
      let half = CGFloat(image.width) / 2
      for (column, expected) in [(0, feed), (1, diaper)] {
        let left = CGFloat(column) * half
        let glyph = CGRect(x: left, y: 0, width: 16 * scale, height: 28 * scale).integral
        try checkCareTimesGlyph(image, in: glyph, id: "\(id) column \(column)")
        let value = CGRect(
          x: left + 20 * scale, y: 0, width: half - 20 * scale, height: 28 * scale
        ).integral
        let width = try careTimesTextWidth(
          image, in: value, expected: expected, probe: "\(id) column \(column)")
        if column == 0 { widths[id] = width }
      }
      if id == "hours" || id == "swapped" {
        let label = id == "hours" ? "Last feed" : "Last diaper"
        XCTAssertTrue(face.label.contains("\(label), 12 hours 59 minutes ago."), face.label)
      }
    }
    XCTAssertGreaterThan(try XCTUnwrap(widths["full"]), try XCTUnwrap(widths["scaled"]))
  }

  private func checkCareTimesGlyph(_ image: CGImage, in rect: CGRect, id: String) throws {
    let glyph = try XCTUnwrap(image.cropping(to: rect))
    var pixels = [UInt8](repeating: 0, count: 16 * 28)
    let ink = try pixels.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(
        CGContext(
          data: bytes.baseAddress, width: 16, height: 28, bitsPerComponent: 8, bytesPerRow: 16,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
      context.draw(glyph, in: CGRect(x: 0, y: 0, width: 16, height: 28))
      return bytes.filter { $0 < 96 }.count
    }
    XCTAssertGreaterThan(ink, 8, id)
  }

  private func careTimesTextWidth(
    _ image: CGImage, in rect: CGRect, expected: String, probe: String
  ) throws -> CGFloat {
    let value = try XCTUnwrap(image.cropping(to: rect))
    // Vision can confuse the half-size "h" with "n" at the native crop size.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let size = CGSize(width: value.width * 3, height: value.height * 3)
    let enlarged = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      UIImage(cgImage: value).draw(in: CGRect(origin: .zero, size: size))
    }
    let normalized: (String) -> String = { reading in
      reading.lowercased().filter { !$0.isWhitespace }
        .replacingOccurrences(
          of: #"(?<=[0-9])n(?=[0-9]|$)"#, with: "h", options: .regularExpression)
    }
    var readings: [[String]] = []
    for candidate in [try XCTUnwrap(enlarged.cgImage), value] {
      let lines = try careTimesTextLines(candidate)
      guard lines.count == 1, let line = lines.first else {
        readings += lines.map { $0.topCandidates(1).map(\.string) }
        continue
      }
      let alternatives = line.topCandidates(5).map(\.string)
      if alternatives.contains(where: { normalized($0) == expected }) {
        return line.boundingBox.width * rect.width
      }
      readings.append(alternatives)
    }
    let attachment = XCTAttachment(image: enlarged)
    attachment.name = "Care times OCR: \(probe), expected \(expected)"
    attachment.lifetime = .keepAlways
    add(attachment)
    return try XCTUnwrap(
      nil as CGFloat?, "\(probe): expected \(expected) on one line; Vision read \(readings)")
  }

  private func careTimesTextLines(_ value: CGImage) throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: value).perform([request])
    return request.results ?? []
  }

  func renderedText(in element: XCUIElement) throws -> String {
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(element.screenshot().image.cgImage))
      .perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }

  func widgetFaceArguments(_ state: String, mode: String) -> [String] {
    [
      "-syntheticJournal", "-syntheticWidget", state,
      "-qaWidgetAppearance", mode, "-qaNow", "2026-01-05T14:41",
    ]
  }

  func lockWidgetArguments(mode: String, estimate: Bool = false) -> [String] {
    widgetFaceArguments("idle", mode: mode)
      + ["-qaLockWidgets", "YES", "-qaLockEstimate", estimate ? "YES" : "NO"]
  }

  enum LockWidgetKind: String, CaseIterable {
    case feed, diaper, estimate

    var states: [String] {
      switch self {
      case .estimate: ["around", "late", "none", "running", "practice", "unavailable"]
      case .feed, .diaper: ["idle", "running", "practice", "unavailable"]
      }
    }
    var captureStates: [String] {
      self == .estimate ? ["around", "none"] : ["idle", "running"]
    }
    var tourStep: String {
      self == .estimate ? "widget-lock-next-feed" : "widget-lock-last-\(rawValue)"
    }

    func faceID(family: String, state: String) -> String {
      "widget-lock-\(rawValue)-\(family)-\(state)"
    }

    func spokenLabel(state: String) -> String {
      let label: String
      switch self {
      case .estimate:
        switch state {
        case "around": return "Next feed estimate: around 3:36 PM."
        case "late": return "Next feed estimate: around 5:31 PM."
        case "running": return "Feed in progress, 12 minutes."
        case "practice": return "Practice. No next feed estimate."
        case "unavailable": return "Next feed estimate, Unavailable."
        default: return "No next feed estimate."
        }
      case .feed:
        if state == "unavailable" { return "Last feed, Unavailable." }
        label =
          state == "idle" ? "Last feed, 2 hours 5 minutes ago." : "Feed in progress, 12 minutes."
      case .diaper:
        if state == "unavailable" { return "Last diaper, Unavailable." }
        label = "Last diaper, 45 minutes ago."
      }
      return state == "practice" ? "Practice. \(label)" : label
    }

    @MainActor
    func spokenLabels(in face: XCUIElement) -> [String] {
      face.descendants(matching: .any).allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
        .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }
  }

  enum QuickLogFixture: String, CaseIterable {
    case idle, running, both, practice, unavailable

    func buttons(for size: HomeSize) -> [String] {
      if self == .practice || self == .unavailable {
        var titles = ["Nursing", "Bottle", "Wet", "Dirty"]
        if size == .medium { titles.append("Pump") }
        return titles.map { "Open Changelog, \($0)" }.sorted()
      }
      var labels = [
        self == .idle ? "Start nursing" : "Stop nursing, 12 minutes",
        "Log bottle", "Log wet diaper", "Log dirty diaper",
      ]
      if size == .medium {
        labels.append(self == .both ? "Stop pumping, 6 minutes" : "Start pumping")
      } else if self == .both {
        labels.removeAll { $0 == "Log dirty diaper" }
        labels.append("Stop pumping, 6 minutes")
      }
      return labels.sorted()
    }
  }

  func quickLogFaceArguments(_ fixture: QuickLogFixture, mode: String) -> [String] {
    widgetFaceArguments(fixture.rawValue, mode: mode) + ["-qaQuickLogWidget", "YES"]
  }

  enum HomeSize: String, CaseIterable {
    case small, medium, large

    var galleryPage: Int {
      switch self {
      case .small: 0
      case .medium: 1
      case .large: 2
      }
    }
  }

  /// Let SpringBoard finish redrawing after an editor, appearance, or screen change.
  func settle() {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "redraw")], timeout: 2)
  }

  func captureSavedPracticeWidget(
    in app: XCUIApplication, on springboard: XCUIApplication,
    choose: (XCUIElement, XCUIElement) -> Void, assertSaved: (String, XCUIApplication) -> Void
  ) throws -> String {
    let widgetPage = try homeWidgetPage(on: springboard)
    let realArguments = app.launchArguments
    app.terminate()
    app.launchArguments += ["-syntheticJournal", "-syntheticPracticeWidget"]
    app.launch()
    choose(app.buttons["Wet"], app.buttons["logDiaper"])
    assertSaved("Wet diaper saved", app)
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.wait(for: \.isEnabled, toEqual: true, timeout: 30))
    bottle.tap()
    let amount = app.buttons["amountChip120"]
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    amount.tap()
    app.buttons["saveBottle"].tap()
    assertSaved("Bottle saved", app)
    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(widgetPage, on: springboard)

    let feed = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label MATCHES %@", ".*Last feed, (just now|[0-9]+ minutes? ago)\\..*")
    ).firstMatch
    _ = feed.waitForExistence(timeout: 60)
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      try requireVisible(feed, "saved practice feed time", on: springboard, family: "small")
      let diaper = section("Practice. Last diaper,", on: springboard)
      try requireVisible(diaper, "practice diaper time", on: springboard, family: "small")
      XCTAssertFalse(diaper.label.contains("not logged"), diaper.label)
      XCTAssertFalse(section("No entries yet.", on: springboard).exists)
      XCTAssertFalse(section("Unavailable", on: springboard).exists)
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "widget-home-small-practice-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    app.terminate()
    app.launchArguments = realArguments
    app.launch()
    return widgetPage
  }

  func homeWidgetPage(on springboard: XCUIApplication) throws -> String {
    let pageControl = springboard.pageIndicators["Page control"]
    XCTAssertTrue(pageControl.waitForExistence(timeout: 10))
    return try XCTUnwrap(pageControl.value as? String)
  }

  func showHomeWidgetPage(_ page: String, on springboard: XCUIApplication) throws {
    var current = try homeWidgetPage(on: springboard)
    for _ in 0..<3 where current != page {
      if current.compare(page, options: .numeric) == .orderedDescending {
        springboard.swipeRight()
      } else {
        springboard.swipeLeft()
      }
      settle()
      current = try homeWidgetPage(on: springboard)
    }
    XCTAssertEqual(current, page)
  }

  func addHomeWidget(_ size: HomeSize, on springboard: XCUIApplication) throws {
    springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
      .press(forDuration: 1.5)
    let done = label("Done", on: springboard)
    _ = done.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(done, "Done", on: springboard, family: "home", wait: false)
    let addWidget = label("Add Widget", on: springboard)
    try openMenu("Edit", revealing: addWidget, step: "Add Widget", on: springboard, family: "home")
    addWidget.tap()
    let search = springboard.searchFields.firstMatch
    try requireVisible(search, "widget gallery search", on: springboard, family: "home")
    search.tap()
    search.typeText("Changelog")
    try tapGalleryResult(on: springboard, family: "home")
    let add = label("Add Widget", on: springboard)
    try requireVisible(add, "widget size chooser", on: springboard, family: size.rawValue)
    let right = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
    let left = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    for _ in 0..<size.galleryPage {
      right.press(forDuration: 0.05, thenDragTo: left)
      settle()
    }
    try tap("Add Widget", on: springboard, family: "home")
    try tap("Done", on: springboard, family: "home")
  }

  func section(_ title: String, on springboard: XCUIApplication) -> XCUIElement {
    springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
  }

  func label(_ name: String, on springboard: XCUIApplication) -> XCUIElement {
    let pattern = "\\s*\(NSRegularExpression.escapedPattern(for: name))\\s*"
    return springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label MATCHES %@", pattern)).firstMatch
  }

  private func tapGalleryResult(on springboard: XCUIApplication, family: String) throws {
    let result = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Changelog", "Care times")
    )
    _ = result.firstMatch.waitForExistence(timeout: 10)
    let visible = result.allElementsBoundByIndex.first(where: \.isHittable) ?? result.firstMatch
    try requireVisible(
      visible, "Changelog / Care times gallery result", on: springboard, family: family, wait: false
    )
    visible.tap()
  }

  private func openMenu(
    _ name: String, revealing destination: XCUIElement, step: String,
    on springboard: XCUIApplication, family: String
  ) throws {
    let trigger = label(name, on: springboard)
    _ = trigger.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(trigger, name, on: springboard, family: family, wait: false)
    settle()
    for _ in 0..<3 {
      if destination.exists { break }
      guard trigger.exists, trigger.isHittable else { break }
      trigger.tap()
      if destination.waitForExistence(timeout: 5) { break }
    }
    try requireVisible(destination, step, on: springboard, family: family, wait: false)
  }

  func tap(_ name: String, on springboard: XCUIApplication, family: String) throws {
    let element = label(name, on: springboard)
    try requireVisible(element, name, on: springboard, family: family)
    element.tap()
  }

  func requireVisible(
    _ element: XCUIElement, _ step: String, on springboard: XCUIApplication, family: String,
    wait: Bool = true
  ) throws {
    let exists = wait ? element.waitForExistence(timeout: 10) : element.exists
    guard exists, element.isHittable else {
      throw HomeWidgetFailure(
        description: "Could not place \(family): \(step)\n\(springboard.debugDescription)")
    }
  }
}
