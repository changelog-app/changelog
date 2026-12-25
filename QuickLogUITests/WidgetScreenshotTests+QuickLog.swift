import UIKit
import XCTest

@MainActor
extension WidgetScreenshotTests {
  func captureQuickLogFaces(in app: XCUIApplication) {
    for fixture: QuickLogFixture in [.idle, .running, .both, .two, .four] {
      for mode in ["light", "dark"] {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + quickLogFaceArguments(fixture, mode: mode)
        app.launch()
        for size in [HomeSize.small, .medium] {
          let face = element("widget-\(size.rawValue)", in: app)
          XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
          XCTAssertEqual(fixture.observedButtons(in: face), fixture.buttons(for: size))
          let attachment = XCTAttachment(screenshot: face.screenshot())
          attachment.name = "widget-quick-log-\(size.rawValue)-\(fixture.rawValue)-\(mode)"
          attachment.lifetime = .keepAlways
          add(attachment)
        }
      }
    }
  }

  func captureInstalledQuickLog(on springboard: XCUIApplication, app: XCUIApplication) throws {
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
      try configure(icon, choices: choices, on: springboard)
      outside.tap()
      let first = ["Log bottle", "Log wet diaper"]
      let rest = size == .small ? [] : ["Log dirty diaper", "Start nursing"]
      requireQuickLogButtons(first + rest, in: icon)
      if size == .small {
        try checkEmptyBottle(in: icon, on: springboard, app: app)
      }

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

  private func configure(
    _ icon: XCUIElement, choices: [String], on springboard: XCUIApplication
  ) throws {
    try editQuickLog(icon, on: springboard)
    for (index, choice) in choices.enumerated() {
      try chooseSlot(index + 1, choice, on: springboard)
    }
    XCTAssertEqual(slot(5, on: springboard).exists, choices.count == 5)
  }

  private func checkEmptyBottle(
    in widget: XCUIElement, on springboard: XCUIApplication, app: XCUIApplication
  ) throws {
    let page = try homeWidgetPage(on: springboard)
    let bottle = widget.buttons["Log bottle"]
    tapWhenEnabled(bottle)
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: Self.busyTimeout))
    let save = app.buttons["saveBottle"]
    XCTAssertTrue(save.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    XCTAssertTrue(app.staticTexts["No entries yet."].waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Today"])
    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(page, on: springboard)
    XCTAssertTrue(bottle.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse((bottle.value as? String ?? "").contains("Logged"))
  }

  /// Editor row `Button N` (iOS 27): a cell with the slot title and one button showing its value, so match the
  /// exact title, not the value, which changes after each choice.
  private func slot(_ position: Int, on springboard: XCUIApplication) -> XCUIElement {
    springboard.cells.containing(title(position)).buttons.firstMatch
  }

  private func title(_ position: Int) -> NSPredicate {
    NSPredicate(
      format: "elementType == %lu AND label == %@", XCUIElement.ElementType.staticText.rawValue,
      "Button \(position)")
  }

  private func chooseSlot(
    _ position: Int, _ choice: String, on springboard: XCUIApplication
  ) throws {
    let field = slot(position, on: springboard)
    // The medium editor's fifth row can sit below the sheet's fold.
    for _ in 0..<2 where field.waitForExistence(timeout: 10) && !field.isHittable {
      springboard.scrollViews.containing(title(1)).firstMatch.swipeUp()
    }
    try requireVisible(field, "Button \(position)", on: springboard, family: "editor")
    field.tap()
    try tap(choice, on: springboard, family: "editor")
  }

  private func requireQuickLogButtons(_ labels: [String], in widget: XCUIElement) {
    for _ in 0..<15 {
      if buttonLabels(in: widget) == labels { return }
      settle()
    }
    XCTAssertEqual(buttonLabels(in: widget), labels)
  }

  /// One snapshot: during an appearance cross-fade SpringBoard briefly shows the outgoing face too, and a
  /// count-then-index read can lose an element between the two queries.
  private func buttonLabels(in widget: XCUIElement) -> [String]? {
    func labels(_ node: any XCUIElementSnapshot) -> [String] {
      (node.elementType == .button ? [node.label] : []) + node.children.flatMap(labels)
    }
    return (try? widget.snapshot()).map(labels)
  }

  private func editQuickLog(_ icon: XCUIElement, on springboard: XCUIApplication) throws {
    icon.press(forDuration: 1.5)
    try tap("Edit Widget", on: springboard, family: "home")
  }

  private func addQuickLogBoard(_ images: [UIImage], named name: String) {
    let size = CGSize(
      width: images.map(\.size.width).reduce(0, +), height: images.map(\.size.height).max() ?? 0)
    let board = UIGraphicsImageRenderer(size: size).image { _ in
      var left: CGFloat = 0
      for image in images {
        image.draw(at: CGPoint(x: left, y: 0))
        left += image.size.width
      }
    }
    let attachment = XCTAttachment(image: board)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
