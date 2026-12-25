import UIKit
import Vision
import XCTest

private struct HomeWidgetFailure: Error, CustomStringConvertible {
  let description: String
}

@MainActor
extension XCTestCase {
  enum QuickLogBoardPage: String, CaseIterable {
    case configured, confirmations
  }

  func boardArguments(_ page: QuickLogBoardPage, mode: String) -> [String] {
    widgetFaceArguments("idle", mode: mode) + ["-qaQuickLogBoard", page.rawValue]
  }

  func verifyQuickLogBoard(_ page: QuickLogBoardPage, in board: XCUIElement) throws {
    let pair = ["Log bottle", "Log wet diaper"]
    let four = pair + ["Log dirty diaper", "Start nursing"]
    func check(_ id: String, _ labels: [String], _ values: [String] = []) throws {
      let panel = board.descendants(matching: .any)["quick-log-panel-\(id)"]
      let buttons = panel.buttons.allElementsBoundByIndex
      let spoken = buttons.map { $0.value as? String ?? "" }
      let expected = values.isEmpty ? Array(repeating: "", count: labels.count) : values
      guard buttons.map(\.label) == labels, spoken == expected else {
        throw HomeWidgetFailure(description: "\(id): \(buttons.map(\.label)), values: \(spoken)")
      }
      if id == "redacted" || id == "standby" {
        let visible = try renderedText(in: panel)
        guard !visible.localizedCaseInsensitiveContains("Logged") else {
          throw HomeWidgetFailure(description: "\(id) showed a confirmation")
        }
      }
    }
    switch page {
    case .configured:
      try check("small-two", pair)
      try check(
        "stop", pair + ["Log dirty diaper", "Stop nursing, 12 minutes"],
        ["Logged", "Logged twice", "Logged", ""])
      try check("medium-two", ["Log bottle", "Start nursing"])
      try check("medium-four", four)
    case .confirmations:
      try check("repeat", four, ["Logged twice", "Logged", "Logged twice", ""])
      try check("redacted", pair)
      try check("standby", pair)
    }
  }
}

@MainActor
extension XCTestCase {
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

  func lockWidgetArguments(mode: String, composition: String = "rows") -> [String] {
    [
      "-syntheticJournal", "-syntheticWidget", "idle", "-qaWidgetAppearance", mode,
      "-qaNow", "2025-12-14T16:15", "-qaLockWidgets", "YES", "-qaLockComposition", composition,
    ]
  }

  enum LockEstimateFixture: String, CaseIterable {
    case ahead, far, old, none, running, practice, unavailable
    case firstUse = "first-use"

    static func faceID(_ state: String) -> String {
      "widget-lock-estimate-\(state)"
    }

    var spokenLabel: String {
      let state =
        switch self {
        case .ahead: "Last feed 2 hours 5 minutes ago. Estimated feed at 5:10 PM."
        case .far: "Last feed 10 minutes ago. Estimated feed at 7:05 PM."
        case .old: "Last feed 14 hours 20 minutes ago. Estimated feed at 12:58 AM."
        case .none: "Last feed 2 hours 5 minutes ago. No estimate."
        case .running: "Feed in progress, 12 minutes. No estimate."
        case .firstUse: "No feed logged. No estimate."
        case .practice: "Last feed 45 minutes ago. Practice."
        case .unavailable: "Unavailable."
        }
      return "Next feed estimate. \(state)"
    }

    var visibleCopy: [String] {
      switch self {
      case .ahead: ["5:10"]
      case .far: ["7:05"]
      case .old: ["12:58"]
      case .none, .running: ["No estimate"]
      case .firstUse: ["Not logged", "No estimate"]
      case .practice: ["Practice"]
      case .unavailable: ["Unavailable"]
      }
    }

    static var rowsLabels: [(String, String)] {
      [("rows-paired", ahead.spokenLabel)]
        + allCases.flatMap { fixture in
          ["", "-xxl"].map { (fixture.rawValue + $0, fixture.spokenLabel) }
        }
    }

    @MainActor
    static func spokenLabels(in face: XCUIElement) -> [String] {
      face.descendants(matching: .any).allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
        .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }
  }

  enum QuickLogFixture: String, CaseIterable {
    case idle, running, both, practice, unavailable
    case two, four

    var slots: String? {
      switch self {
      case .two: "wet,off,bottle,off,off"
      case .four: "pump,dirty,nursing,bottle,off"
      default: nil
      }
    }

    @MainActor func observedButtons(in face: XCUIElement) -> [String] {
      let labels = face.buttons.allElementsBoundByIndex.map(\.label)
      return slots == nil ? labels.sorted() : labels
    }

    func buttons(for size: HomeSize) -> [String] {
      if self == .two { return ["Log wet diaper", "Log bottle"] }
      if self == .four {
        return ["Start pumping", "Log dirty diaper", "Start nursing", "Log bottle"]
      }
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
    let state = fixture.slots == nil ? fixture.rawValue : QuickLogFixture.idle.rawValue
    return widgetFaceArguments(state, mode: mode) + ["-qaQuickLogWidget", "YES"]
      + (fixture.slots.map { ["-qaQuickLogSlots", $0] } ?? [])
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

  func captureWidgetUnitChange(
    in app: XCUIApplication, on springboard: XCUIApplication,
    selectVolume: (String, XCUIApplication) -> Void
  ) throws {
    let page = try homeWidgetPage(on: springboard)
    app.activate()
    selectVolume("Fluid ounces", app)
    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(page, on: springboard)
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      let feed = section("Last feed, bottle, 4.06 fluid ounces", on: springboard)
      try requireWidgetUpdate(feed, "updated bottle unit", on: springboard, family: "small")
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "widget-home-small-volume-\(mode)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    XCUIDevice.shared.appearance = .light
    app.activate()
    selectVolume("Milliliters", app)
    XCUIDevice.shared.press(.home)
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

  func addHomeWidget(
    _ size: HomeSize, on springboard: XCUIApplication, quickLog: Bool = false
  ) throws {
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
    let title = label("Quick log", on: springboard)
    let pages = quickLog ? 5 : size.galleryPage
    for _ in 0..<pages where !quickLog || !title.isHittable {
      right.press(forDuration: 0.05, thenDragTo: left)
      settle()
    }
    if quickLog {
      try requireVisible(title, "Quick log gallery", on: springboard, family: size.rawValue)
      if size == .medium {
        right.press(forDuration: 0.05, thenDragTo: left)
        settle()
      }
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

  // WidgetKit can coalesce reloads after saves, preference changes and mode switches.
  func requireWidgetUpdate(
    _ element: XCUIElement, _ step: String, on springboard: XCUIApplication, family: String
  ) throws {
    guard element.waitForExistence(timeout: 60), element.isHittable else {
      throw HomeWidgetFailure(
        description: "Widget did not update \(family): \(step)\n\(springboard.debugDescription)")
    }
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
