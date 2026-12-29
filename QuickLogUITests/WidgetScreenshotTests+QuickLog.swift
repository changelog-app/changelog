import UIKit
import XCTest

@MainActor
extension WidgetScreenshotTests {
  /// Adds the medium widget, picks its buttons in iOS's editor and takes pictures of both.
  func installQuickLog(on springboard: XCUIApplication) throws -> XCUIElement {
    let outside = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.1))
    defer { XCUIDevice.shared.appearance = .light }
    try addHomeWidget(.medium, on: springboard, quickLog: true)
    let icon = springboard.icons.matching(
      NSPredicate(format: "identifier == %@ AND value == %@", "Changelog", "Widget")
    ).firstMatch
    try requireVisible(icon, "installed Quick log", on: springboard, family: "medium")
    // Not the default order, and one button fewer.
    let choices = ["Wet", "Bottle", "Dirty", "Nursing", "Off"]
    try editQuickLog(icon, on: springboard)
    for (index, choice) in choices.enumerated() {
      try visibleSlot("Button \(index + 1)", on: springboard).tap()
      try tap(choice, on: springboard, family: "editor")
    }
    outside.tap()

    var editors: [String: UIImage] = [:]
    var faces: [String: UIImage] = [:]
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      requireQuickLogButtons(
        ["Log wet diaper", "Log bottle", "Log dirty diaper", "Start nursing"], in: icon)
      faces[mode] = icon.screenshot().image
      try editQuickLog(icon, on: springboard)
      _ = try visibleSlot("Button 1", on: springboard)
      settle()
      editors[mode] = XCUIScreen.main.screenshot().image
      outside.tap()
      settle()
    }
    try addPair(editors, named: "widget-quick-log-edit", gap: 40)  // It dims the Home Screen.
    try addPair(faces, named: "widget-quick-log-installed", gap: 60)
    return icon
  }

  func tapBottleOnce(on widget: XCUIElement) {
    let bottle = widget.buttons["Log bottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: Self.busyTimeout))
    bottle.tap()
    let logged = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "Logged"), object: bottle)
    XCTAssertEqual(XCTWaiter.wait(for: [logged], timeout: Self.busyTimeout), .completed)
  }

  /// Attaches both modes. The Home Screen has to follow the switch: dark is darker by at least `gap`.
  private func addPair(_ pictures: [String: UIImage], named name: String, gap: Int) throws {
    let red = try ["light", "dark"].map { mode in
      let image = try XCTUnwrap(pictures[mode])
      let attachment = XCTAttachment(image: image)
      attachment.name = "\(name)-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
      return try evidenceRGB(in: XCTUnwrap(image.cgImage))[0]
    }
    XCTAssertGreaterThan(red[0], red[1] + gap, "\(name) never turned dark")
  }

  private func visibleSlot(_ title: String, on springboard: XCUIApplication) throws -> XCUIElement {
    let field = springboard.cells.containing(.staticText, identifier: title).buttons.firstMatch
    let editor = springboard.scrollViews.containing(.staticText, identifier: "Button 1").firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 30), "The editor never loaded its slots.")
    // The widget's description fills the top of the editor, so the last slot starts below the fold.
    for _ in 0..<2 where !field.wait(for: \.isHittable, toEqual: true, timeout: 2) {
      editor.swipeUp()
    }
    try requireVisible(field, title, on: springboard, family: "editor")
    return field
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
}
