import UIKit
import XCTest

@MainActor
extension WidgetScreenshotTests {
  func captureQuickLogFaces(in app: XCUIApplication) throws {
    for fixture: QuickLogFixture in [.idle, .running, .two, .four] {
      for mode in ["light", "dark"] {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + quickLogFaceArguments(fixture, mode: mode)
        app.launch()
        for size in [HomeSize.small, .medium] {
          let face = element("widget-\(size.rawValue)", in: app)
          XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
          XCTAssertEqual(fixture.observedButtons(in: face), fixture.buttons)
          let shot = face.screenshot()
          let attachment = XCTAttachment(screenshot: shot)
          attachment.name = "widget-quick-log-\(size.rawValue)-\(fixture.rawValue)-\(mode)"
          attachment.lifetime = .keepAlways
          add(attachment)
          clayFaces["\(fixture.rawValue)-\(mode)", default: []].append(shot.image)
        }
      }
    }
    captureQuickLogBoards(in: app)
    try captureQuickLogAtTextCap(in: app)
  }

  private func captureQuickLogAtTextCap(in app: XCUIApplication) throws {
    for mode in ["light", "dark"] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + quickLogFaceArguments(.running, mode: mode)
        + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]
        + ["-qaWidgetBoldText", "YES"]
      app.launch()
      let face = element("widget-medium", in: app)
      XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertEqual(
        QuickLogFixture.running.observedButtons(in: face), QuickLogFixture.running.buttons)
      let key = face.buttons["Stop nursing, 12 minutes"]
      XCTAssertTrue(face.frame.contains(key.frame))
      let text = try renderedText(in: key).lowercased().filter { !$0.isWhitespace }
      XCTAssertTrue(text.contains("stop") && text.contains("12min"), text)
      let attachment = XCTAttachment(screenshot: face.screenshot())
      attachment.name = "widget-quick-log-medium-running-xxl-bold-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  func captureInstalledQuickLog(
    on springboard: XCUIApplication, checkFallbackAndSeed: (XCUIElement) throws -> Void
  ) throws {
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
      let titles = try fillSlots(icon, size: size, choices: choices, on: springboard)
      outside.tap()
      let first = ["Log bottle", "Log wet diaper"]
      let rest = size == .small ? [] : ["Log dirty diaper", "Start nursing"]
      requireQuickLogButtons(first + rest, in: icon)

      try editQuickLog(icon, on: springboard)
      try chooseSlot(titles[0], "Wet", on: springboard)
      try chooseSlot(titles[1], "Bottle", on: springboard)
      outside.tap()
      for mode in ["light", "dark"] {
        XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
        settle()
        requireQuickLogButtons([first[1], first[0]] + rest, in: icon)
        faces[mode, default: []].append(icon.screenshot().image)
        try editQuickLog(icon, on: springboard)
        _ = try visibleSlot(titles[0], on: springboard)
        _ = try visibleSlot(try XCTUnwrap(titles.last), on: springboard)
        settle()
        editors[mode, default: []].append(XCUIScreen.main.screenshot().image)
        outside.tap()
        settle()
      }
      if size == .small {
        try checkFallbackAndSeed(icon)
      } else {
        repeatBottle(from: icon)
      }
      icon.press(forDuration: 1.5)
      try tap("Remove Widget", on: springboard, family: "home")
      try tap("Remove", on: springboard, family: "home")
      XCTAssertTrue(icon.waitForNonExistence(timeout: 10))
    }
    try addPair(editors, named: "widget-quick-log-edit", gap: 40)  // It dims the Home Screen.
    try addPair(faces, named: "widget-quick-log-installed", gap: 60)
  }

  /// Attaches both modes. The Home Screen has to follow the switch: dark is darker by at least `gap`.
  private func addPair(_ pictures: [String: [UIImage]], named name: String, gap: Int) throws {
    let red = try ["light", "dark"].map { mode in
      let images = try XCTUnwrap(pictures[mode])
      addQuickLogBoard(images, named: "\(name)-\(mode)")
      return try images.map { try evidenceRGB(in: XCTUnwrap($0.cgImage))[0] }
    }
    XCTAssertTrue(
      zip(red[0], red[1]).allSatisfy { $0 > $1 + gap }, "\(name) never turned dark: \(red)")
  }

  /// One real tap: no unit test reaches the way from the installed button to the journal.
  private func repeatBottle(from widget: XCUIElement) {
    let bottle = widget.buttons["Log bottle"]
    bottle.tap()
    let logged = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "Logged"), object: bottle)
    XCTAssertEqual(XCTWaiter.wait(for: [logged], timeout: Self.busyTimeout), .completed)
  }

  private func fillSlots(
    _ icon: XCUIElement, size: HomeSize, choices: [String], on springboard: XCUIApplication
  ) throws -> [String] {
    let titles =
      size == .small
      ? ["Top left", "Top right", "Bottom left", "Bottom right"]
      : (1...5).map { "Button \($0)" }
    try editQuickLog(icon, on: springboard)
    for (title, choice) in zip(titles, choices) {
      try chooseSlot(title, choice, on: springboard)
    }
    XCTAssertEqual(editorSlot("Button 5", on: springboard).exists, size == .medium)
    return titles
  }

  private func editorSlot(_ title: String, on springboard: XCUIApplication) -> XCUIElement {
    springboard.cells.containing(.staticText, identifier: title).buttons.firstMatch
  }

  private func visibleSlot(_ title: String, on springboard: XCUIApplication) throws -> XCUIElement {
    let field = editorSlot(title, on: springboard)
    let first = title.hasPrefix("Button") ? "Button 1" : "Top left"
    let editor = springboard.scrollViews.containing(.staticText, identifier: first).firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 30), "The editor never loaded its slots.")
    // The widget's description fills the top of the editor, so the last slot of either size starts below the fold.
    for _ in 0..<2 where !field.wait(for: \.isHittable, toEqual: true, timeout: 2) {
      editor.swipeUp()
    }
    try requireVisible(field, title, on: springboard, family: "editor")
    return field
  }

  private func chooseSlot(
    _ title: String, _ choice: String, on springboard: XCUIApplication
  ) throws {
    try visibleSlot(title, on: springboard).tap()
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
