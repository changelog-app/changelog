import UIKit
import XCTest
import notify

/// `builder look` (scripts/mac_builder.py) on the simulator: one test that stays open and does the steps it finds in
/// its folder, so that a missed one costs seconds, not a new build and the way back to the spot. A test target of its
/// own, only in the builder's project: it needs nothing from the app's tests and works while those don't compile.
final class BuilderLook: XCTestCase {
  fileprivate struct Miss: Error { let why: String }
  fileprivate typealias Node = any XCUIElementSnapshot

  /// What XCTest would have failed the test with.
  private var trouble: String?
  private var answer: FileHandle?
  private var folder = URL(filePath: "/")
  /// The app as last read, also what is off the screen.
  @MainActor private var tree: [Node] = []
  @MainActor private lazy var app = XCUIApplication()
  @MainActor private lazy var home = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  override func record(_ issue: XCTIssue) { trouble = trouble ?? issue.compactDescription }

  @MainActor
  func testLook() throws {
    folder = URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment["BUILDER_LOOK"]))
    let steps = folder.appending(path: "steps.json")
    let end = folder.appending(path: "end").path
    try Data().write(to: folder.appending(path: "ready"))
    var idle = Date.now
    while idle.timeIntervalSinceNow > -30 * 60, !FileManager.default.fileExists(atPath: end) {
      guard let asked = try? Data(contentsOf: steps) else {
        pause(0.1)
        continue
      }
      try FileManager.default.removeItem(at: steps)
      let file = folder.appending(path: "answer")
      try Data().write(to: file)
      answer = try FileHandle(forWritingTo: file)
      say(walk(try JSONDecoder().decode([[String]].self, from: asked)) ? "done" : "missed")
      idle = .now
    }
    app.terminate()
  }

  /// Up to the first step that fails, then says what is on the screen instead.
  @MainActor
  private func walk(_ steps: [[String]]) -> Bool {
    for (index, step) in steps.enumerated() {
      trouble = nil
      if !step[0].hasSuffix("launch"), app.state == .notRunning {
        say("missed \(index + 1): the app isn't running. It crashed, or nothing launched it")
        return false
      }
      do {
        try perform(step[0], step.count > 1 ? step[1] : "", Array(step.dropFirst()))
        if let trouble { throw Miss(why: trouble) }
        if app.state == .notRunning { throw Miss(why: "the app crashed") }
        say("did \(index + 1)")
      } catch {
        say("missed \(index + 1): \(short((error as? Miss)?.why ?? "\(error)", 300))")
        say("Go on from here. On the screen:")
        ((try? look()).map(list) ?? []).forEach(say)
        return false
      }
    }
    return true
  }

  @MainActor
  private func perform(_ step: String, _ name: String, _ all: [String]) throws {
    switch step {
    case "launch": launch(all)
    case "relaunch":
      app.launchArguments += all
      app.launch()
    case "home":
      XCUIDevice.shared.press(.home)
      for _ in 0..<50 where app.state == .runningForeground { pause(0.1) }
    case "back": app.activate()
    case "tap", "hold", "drag": try touch(step, name, all.dropFirst().map { Double($0) })
    case "scroll": try scroll(to: name)
    case "type":
      _ = try find("keyboard")
      app.typeText(name)
    case "clear":
      _ = try find("keyboard")
      let typing = NSPredicate(format: "hasKeyboardFocus == true")
      let field = app.descendants(matching: .any).matching(typing).firstMatch
      let old = field.value as? String ?? ""
      app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
      let left = field.value as? String ?? ""
      if !left.isEmpty, left != field.placeholderValue, old.hasSuffix(left) {
        throw Miss(why: "\(short(left, 40)) is left. Tap its end first")
      }
    case "wait": _ = try find(name, for: 30)
    case "gone":
      let deadline = Date.now + 30
      while !matches(name, in: try look()).isEmpty {
        if deadline < .now { throw Miss(why: "\(name) is still there") }
        pause(0.2)
      }
    case "pause": pause(Double(name) ?? 1)
    case "show": show(name, in: try look())
    case "list": list(try look()).forEach(say)
    case "picture": try picture(name)
    default: throw Miss(why: "no such step")
    }
  }

  /// As `launchOnFreshSimulator`.
  @MainActor
  private func launch(_ options: [String]) {
    app.launchArguments = ["-qaAppearanceHour", "12"] + options
    for (option, value) in [
      ("-qaJournal", UUID().uuidString), ("-bottleVolumeUnit", "milliliters"),
    ] where !options.contains(option) { app.launchArguments += [option, value] }
    XCUIDevice.shared.appearance = .light
    app.launch()
  }

  fileprivate func say(_ line: String) { answer?.write(Data("\(line)\n".utf8)) }

  fileprivate func short(_ text: String, _ most: Int) -> String {
    let line = text.replacing("\n", with: " ")
    return line.count > most ? line.prefix(most) + "…" : line
  }

  fileprivate func pause(_ seconds: TimeInterval) {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Pause")], timeout: seconds)
  }
}

// MARK: What is on the screen

@MainActor
extension BuilderLook {
  /// The app, or the Home Screen and what iOS shows over the app.
  private var front: XCUIApplication { app.state == .runningForeground ? app : home }

  /// What is on the screen, in one read: each question to XCTest takes up to a second on the builder's Mac.
  private func look() throws -> [Node] {
    for _ in 0..<20 {
      let root = try front.snapshot()
      var seen: [Node] = []
      tree = []
      func add(_ node: Node, key: Bool) {
        tree.append(node)
        // The keys would hide everything else.
        if !key, node.frame.intersects(root.frame), !node.frame.isEmpty { seen.append(node) }
        for child in node.children { add(child, key: key || node.elementType == .keyboard) }
      }
      for child in root.children { add(child, key: false) }
      if seen.contains(where: { !$0.identifier.isEmpty || !$0.label.isEmpty }) { return seen }
      pause(0.2)  // Empty while a drawer closes.
    }
    return []
  }

  /// By identifier or label, else by kind, else by a part of the label.
  private func matches(_ name: String, in nodes: [Node]) -> [Node] {
    let ways: [(Node) -> Bool] = [
      { $0.identifier == name || $0.label == name }, { self.kind($0) == name },
      { $0.label.localizedCaseInsensitiveContains(name) },
    ]
    return ways.lazy.map(nodes.filter).first { !$0.isEmpty } ?? []
  }

  /// Waits until it is there and enabled, and for it to rest.
  private func find(
    _ name: String, enabled: Bool = false, for seconds: TimeInterval = 4
  ) throws -> Node {
    let deadline = Date.now + seconds
    var last: CGRect?
    while true {
      let found = matches(name, in: try look())
      let ready = enabled ? found.filter(\.isEnabled) : found
      // One name for several: the first that can be reached.
      let node = ready.count < 2 ? ready.first : ready.first(where: reachable) ?? ready.first
      if let node, node.frame == last || deadline < .now {
        if ready.count > 1 { say("\(ready.count) named \(name), this one: \(line(node))") }
        return node
      }
      last = node?.frame
      if deadline < .now {
        throw Miss(why: found.isEmpty ? "no \(name)" : "\(name) is disabled")
      }
      pause(0.1)
    }
  }

  /// Asked while it still moves, XCTest calls the test failed: no reason to call the step missed.
  private func reachable(_ node: Node) -> Bool {
    let before = trouble
    defer { trouble = before }
    return element(node).isHittable
  }

  private func element(_ node: Node) -> XCUIElement {
    // By the label only if it has to: a running timer changes it.
    let key = node.identifier.isEmpty ? "label" : "identifier"
    let name = node.identifier.isEmpty ? node.label : node.identifier
    let twins = tree.filter {
      $0.elementType == node.elementType && (key == "label" ? $0.label : $0.identifier) == name
    }
    let same = front.descendants(matching: node.elementType)
      .matching(NSPredicate(format: "%K == %@", key, name))
    let place = twins.firstIndex { $0.frame == node.frame } ?? 0
    return twins.count < 2 ? same.firstMatch : same.element(boundBy: place)
  }

  private func show(_ name: String, in nodes: [Node]) {
    let found = matches(name, in: nodes)
    if found.isEmpty { say("no \(name)") }
    for node in found.prefix(8) {
      let box = node.frame.integral
      say(
        "\(line(node)), at \(Int(box.minX)) \(Int(box.minY)), size \(Int(box.width)) \(Int(box.height))"
      )
    }
  }

  private func list(_ nodes: [Node]) -> [String] {
    var lines: [String] = []
    let spoken = nodes.filter { $0.elementType != .staticText }
      .map { "\($0.label) \($0.value ?? "")" }
    for node in nodes where ![.image, .toolbar, .tabBar].contains(node.elementType) {
      if node.identifier.isEmpty {
        // A text that is a part of its button, and boxes without a name.
        let part = spoken.contains { $0.localizedCaseInsensitiveContains(node.label) }
        if node.label.isEmpty || node.elementType == .staticText && part { continue }
      }
      let line = line(node)
      if !lines.contains(line) { lines.append(line) }
    }
    return lines.count > 60 ? lines.suffix(60) + ["and \(lines.count - 60) more"] : lines
  }

  /// Kind, identifier, "label" = value.
  private func line(_ node: Node) -> String {
    let value = node.value.map { "\($0)" } ?? ""
    return [
      kind(node), node.identifier, node.label.isEmpty ? "" : "\"\(short(node.label, 60))\"",
      value.isEmpty || value == node.label ? "" : "= \(short(value, 40))",
      node.isSelected ? "(selected)" : "", node.isEnabled ? "" : "(disabled)",
    ].filter { !$0.isEmpty }.joined(separator: " ")
  }

  private func kind(_ node: Node) -> String {
    switch node.elementType {
    case .button: "button"
    case .staticText: "text"
    case .textField, .secureTextField, .textView, .searchField: "field"
    case .switch, .toggle: "switch"
    case .keyboard: "keyboard"
    case .pickerWheel: "wheel"
    case .datePicker: "calendar"
    case .slider: "slider"
    case .cell: "cell"
    case .collectionView, .table, .scrollView: "scroll"
    case .navigationBar: "bar"
    case .alert: "alert"
    case .menuItem: "menu item"
    case .icon: "icon"
    default: "element"
    }
  }
}

// MARK: Touches and pictures

@MainActor
extension BuilderLook {
  private func touch(_ step: String, _ name: String, _ numbers: [Double?]) throws {
    let node = try find(name, enabled: step != "drag")
    let given = numbers.compactMap { $0 }
    switch step {
    case "tap" where given.isEmpty: element(node).tap()
    case "tap": point(node, given[0], given[1]).tap()
    case "hold":
      point(node, numbers[0] ?? 0.5, numbers[1] ?? 0.5).press(forDuration: numbers[2] ?? 1)
    default:
      drag(
        from: point(node, given[0], given[1]), to: point(node, given[2], given[3]),
        after: numbers[4] ?? 0.05)
    }
  }

  private func point(_ node: Node, _ across: Double, _ down: Double) -> XCUICoordinate {
    front.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(
        dx: node.frame.minX + node.frame.width * across,
        dy: node.frame.minY + node.frame.height * down))
  }

  private func drag(
    from start: XCUICoordinate, to end: XCUICoordinate, after: TimeInterval = 0.05
  ) {
    // The rest at the end keeps a list from rolling on.
    start.press(
      forDuration: after, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  /// Down in the list in front, half of it at a time. Not up: that would pull a drawer closed.
  private func scroll(to name: String) throws {
    var last: [CGRect] = []
    var still = 0
    for _ in 0..<15 where still < 2 {
      let nodes = try look()
      if matches(name, in: nodes).contains(where: reachable) { return }
      let list = nodes.last { kind($0) == "scroll" && $0.frame.height > 150 }
      guard let list else { break }
      still = nodes.map(\.frame) == last ? still + 1 : 0
      last = nodes.map(\.frame)
      // In the margin: a button would take the touch for its own.
      drag(from: point(list, 0.02, 0.75), to: point(list, 0.02, 0.25))
    }
    throw Miss(why: "no \(name) further down")
  }

  /// As `shoot`: light and dark of one spot, once its colors have changed and nothing moves. The Home Screen in
  /// light only.
  private func picture(_ name: String) throws {
    let inApp = app.state == .runningForeground
    defer { turn("light") }
    for mode in name.contains("light") && inApp ? ["light", "dark"] : ["light"] {
      turn(mode)
      let deadline = Date.now + 10
      while inApp, try !shows(mode, front.screenshot()), deadline > .now { pause(0.25) }
      pause(0.5)
      let shot = front.screenshot()
      let name = mode == "light" ? name : name.replacing("light", with: "dark")
      try shot.pngRepresentation.write(to: folder.appending(path: "\(name).png"))
      say("picture \(name)")
      if inApp, try !shows(mode, shot) { say("\(name) may not be \(mode) yet: check it") }
    }
  }

  private func turn(_ mode: String) { notify_post("com.kivarsha.changelog.qa-appearance.\(mode)") }

  /// By the brightness of the whole screen: 169 to 244 in light, 25 to 48 in dark (2026-12-27).
  private func shows(_ mode: String, _ shot: XCUIScreenshot) throws -> Bool {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(
      try XCTUnwrap(shot.image.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let red = try XCTUnwrap(context.data).load(as: UInt8.self)
    return mode == "light" ? red > 150 : red < 70
  }
}
