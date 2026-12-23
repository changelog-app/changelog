import UIKit
import Vision
import XCTest

private struct HomeWidgetFailure: Error, CustomStringConvertible {
  let description: String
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

  func captureInstalledQuickLog(on springboard: XCUIApplication) throws {
    var editors: [String: [UIImage]] = [:]
    var faces: [String: [UIImage]] = [:]
    let outside = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.1))
    defer { XCUIDevice.shared.appearance = .light }
    for (size, choices) in [
      (HomeSize.small, ["Bottle", "Wet", "Off", "Off"]),
      (HomeSize.medium, ["Bottle", "Wet", "Dirty", "Nursing", "Off"]),
    ] {
      XCUIDevice.shared.appearance = .light
      try addHomeWidget(size, on: springboard, quickLog: true)
      let icon = springboard.icons.matching(
        NSPredicate(format: "identifier == %@ AND value == %@", "Changelog", "Widget")
      ).firstMatch
      try requireVisible(icon, "installed Quick log", on: springboard, family: size.rawValue)
      try editQuickLog(icon, on: springboard)
      for (index, choice) in choices.enumerated() {
        try chooseSlot(index + 1, choice, on: springboard)
      }
      XCTAssertEqual(slot(5, on: springboard).exists, size == .medium)
      outside.tap()
      let first = ["Log bottle", "Log wet diaper"]
      let rest = size == .small ? [] : ["Log dirty diaper", "Start nursing"]
      requireQuickLogButtons(first + rest, in: icon)

      try editQuickLog(icon, on: springboard)
      try chooseSlot(1, "Wet", on: springboard)
      try chooseSlot(2, "Bottle", on: springboard)
      for mode in ["light", "dark"] {
        XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
        settle()
        try requireVisible(slot(1, on: springboard), "Button 1", on: springboard, family: "editor")
        editors[mode, default: []].append(XCUIScreen.main.screenshot().image)
      }
      outside.tap()
      for mode in ["light", "dark"] {
        XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
        settle()
        requireQuickLogButtons([first[1], first[0]] + rest, in: icon)
        faces[mode, default: []].append(icon.screenshot().image)
      }
      icon.press(forDuration: 1.5)
      try tap("Remove Widget", on: springboard, family: "home")
      try tap("Remove", on: springboard, family: "home")
      XCTAssertTrue(icon.waitForNonExistence(timeout: 10))
    }
    for mode in ["light", "dark"] {
      addQuickLogBoard(try XCTUnwrap(editors[mode]), named: "widget-quick-log-edit-\(mode)")
      addQuickLogBoard(try XCTUnwrap(faces[mode]), named: "widget-quick-log-board-\(mode)")
    }
  }

  private func slot(_ position: Int, on springboard: XCUIApplication) -> XCUIElement {
    springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Button \(position)"))
      .firstMatch
  }

  private func chooseSlot(
    _ position: Int, _ choice: String, on springboard: XCUIApplication
  ) throws {
    let field = slot(position, on: springboard)
    try requireVisible(field, "Button \(position)", on: springboard, family: "editor")
    field.tap()
    try tap(choice, on: springboard, family: "editor")
  }

  private func requireQuickLogButtons(_ labels: [String], in widget: XCUIElement) {
    for _ in 0..<15 {
      if widget.buttons.allElementsBoundByIndex.map(\.label) == labels { return }
      settle()
    }
    XCTAssertEqual(widget.buttons.allElementsBoundByIndex.map(\.label), labels)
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
