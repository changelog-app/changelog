import UIKit
import XCTest

@MainActor
final class QATour {
  enum Status: String, Encodable {
    case passed, failed, notShipped, notCovered
  }

  struct Gap: Error {
    let status: Status
    let reason: String
  }

  private struct Step: Encodable {
    let id: String
    let mode: String
    let status: Status
    let reason: String?
    let screenshot: String?
    let spokenReply: String?
    let note: String?
    let audit: [String]?
    let flow: String?
  }

  private struct Manifest: Encodable {
    let version = 1
    let caregiver = "Partner"
    let commit: String
    let device: String
    var steps: [Step] = []
  }

  let app = XCUIApplication()
  private let directory: URL
  private var manifest: Manifest
  private(set) var mode = "light"
  let appearance: String
  var modesIncludingAX5: [String] { appearance == "dark" ? ["dark"] : ["light", "ax5"] }
  private var stepScreenshot: XCUIScreenshot?
  private var stepAudit: [String]?
  var reply: String?
  var note: String?
  var afterCapture: (() -> Void)?

  init() throws {
    let env = ProcessInfo.processInfo.environment
    appearance = env["QA_TOUR_MODE"] ?? "light"
    guard let output = env["QA_TOUR_DIR"], !output.isEmpty else {
      throw XCTSkip("QA tour requires a fresh synthetic simulator and QA_TOUR_DIR.")
    }
    directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    manifest = Manifest(
      commit: env["QA_TOUR_COMMIT"] ?? "local", device: env["QA_TOUR_DEVICE"] ?? "")
  }

  func launch(
    _ mode: String, journal: UUID = UUID(), interval: Int? = 0,
    automaticAppearance: Bool = false, hour: String? = nil, extra: [String] = []
  ) {
    self.mode = mode
    app.launchArguments =
      [
        "-qaJournal", journal.uuidString,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra
    if !automaticAppearance { app.launchArguments += ["-qaAppearanceHour", "12"] }
    if let interval {
      app.launchArguments += ["-nextFeedIntervalMinutes", String(interval)]
      if interval > 0 { app.launchArguments += ["-nextFeedEstimateMode", "fixed"] }
    }
    if let hour { app.launchArguments += ["-qaNow", "2026-12-15T\(hour):00"] }
    if mode == "ax5" {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    relaunch()
  }

  func relaunch() {
    app.terminate()
    app.launch()
  }

  func assertQuickLogReachable(_ id: String) {
    let journal = UUID()
    launch("ax5", journal: journal, extra: ["-qaShortcut", "bottle"])
    step(id, audit: true, flow: "quick-log") {
      try requireProbe("reply=Bottle saved.")
      launch("ax5", journal: journal, hour: "12")
      try requireProbe("ax5=true")
      let feed = element("lastFeed")
      try require(feed)
      try check(feed.label.contains("Bottle"), "Expected a bottle in Last feed")

      let bar = app.navigationBars["Today"]
      let tabs = app.tabBars.firstMatch
      try require(bar)
      try require(tabs)
      let top = bar.frame.maxY
      let bottom = tabs.frame.minY
      let reachable = ["logBottle", "logDiaper", "logNursing", "logPump"].contains { id in
        let button = app.buttons[id]
        guard button.exists, button.isEnabled, button.isHittable else { return false }
        let frame = button.frame
        return frame.minY >= top && frame.maxY <= bottom
      }
      try check(reachable, "No quick log button fully visible and tappable before scrolling")
    }
  }

  func step(
    _ id: String, mode: String? = nil, capture: Bool = true, audit: Bool = false,
    flow: String? = nil,
    _ body: () throws -> Void
  ) {
    let mode = mode ?? self.mode
    reply = nil
    note = nil
    stepScreenshot = nil
    stepAudit = nil
    var status = Status.passed
    var reason: String?
    var screenshot: String?
    do {
      try body()
    } catch let gap as Gap {
      status = gap.status
      reason = gap.reason
    } catch {
      status = .failed
      reason = String(describing: error)
    }
    if let image = stepScreenshot ?? (capture ? XCUIScreen.main.screenshot() : nil) {
      let filename = "\(mode)-\(id).png"
      do {
        try image.pngRepresentation.write(to: directory.appending(path: filename))
        screenshot = filename
      } catch {
        XCTFail("Could not write \(filename): \(error)")
      }
    }
    manifest.steps.append(
      Step(
        id: id, mode: mode, status: status, reason: reason, screenshot: screenshot,
        spokenReply: reply, note: note, audit: audit ? (stepAudit ?? accessibilityAudit()) : nil,
        flow: flow))
    afterCapture?()
    afterCapture = nil
  }

  func preserveEvidence(audit: Bool = true) {
    stepScreenshot = XCUIScreen.main.screenshot()
    if audit { stepAudit = accessibilityAudit() }
  }

  func accessibilityAudit() -> [String] {
    // An audit over an open alert or action sheet dismisses it (debug run 50446561699).
    if app.alerts.firstMatch.exists || app.sheets.firstMatch.exists { return [] }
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
    return issues
  }

  var failures: [String] {
    manifest.steps.filter { $0.status != .passed }
      .map { "\($0.mode) \($0.id): \($0.reason ?? "")" }
  }

  func finish() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(manifest).write(to: directory.appending(path: "manifest.json"))
  }
}

extension QATour {
  func tab(_ title: String) -> XCUIElement { app.tabBars.buttons[title] }

  func element(_ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  func labeled(_ prefix: String) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }

  func banner(_ title: String) -> XCUIElement {
    app.staticTexts.matching(identifier: "savedBanner")
      .matching(NSPredicate(format: "label == %@", title)).firstMatch
  }

  func rows(_ prefix: String) -> XCUIElementQuery {
    app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
  }

  func row(_ prefix: String) -> XCUIElement { rows(prefix).firstMatch }

  func check(_ condition: Bool, _ reason: String) throws {
    guard condition else { throw Gap(status: .failed, reason: reason) }
  }

  func require(_ element: XCUIElement) throws {
    try check(element.waitForExistence(timeout: 5), "Selector not found: \(element)")
  }

  func press(_ element: XCUIElement) throws {
    try require(element)
    try check(element.isHittable && element.isEnabled, "Control not available: \(element)")
    element.tap()
  }

  func pressSettingsAction(_ id: String) throws {
    let target = element(id)
    let scroll = app.scrollViews["settingsScroll"]
    try require(scroll)
    for _ in 0..<4 where !target.isHittable { scroll.swipeUp() }
    try press(target)
  }

  func reveal(_ targets: [XCUIElement], clearingLogTray: Bool = false) throws {
    let scroll = app.scrollViews.firstMatch
    try require(scroll)
    for attempt in 0...8 {
      let screen = app.frame
      let top = max(app.navigationBars.firstMatch.frame.maxY, screen.minY)
      var bottom = min(app.tabBars.firstMatch.frame.minY, screen.maxY)
      if clearingLogTray {
        let tray = element("logTray")
        if tray.exists { bottom = min(bottom, tray.frame.minY) }
        bottom = min(bottom, scroll.frame.maxY) - 11
      }
      let visible = CGRect(x: screen.minX, y: top, width: screen.width, height: bottom - top)
      let bounds = mode == "ax5" ? visible.intersection(scroll.frame) : visible
      if targets.allSatisfy({
        $0.exists && !$0.frame.isEmpty && bounds.contains($0.frame) && $0.isHittable
      }) {
        return
      }
      if attempt == 8 { break }
      let target = targets.filter(\.exists).reduce(CGRect.null) { $0.union($1.frame) }
      let offset =
        target.minY < bounds.minY
        ? bounds.minY - target.minY + 8 : min(-24, bounds.maxY - target.maxY - 8)
      let fraction = offset.isFinite ? min(0.25, max(-0.25, offset / scroll.frame.height)) : -0.25
      let start = scroll.coordinate(
        withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
      let end = scroll.coordinate(
        withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42 + fraction))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    throw Gap(status: .failed, reason: "Not fully visible: \(targets)")
  }

  @discardableResult
  func requireProbe(_ text: String) throws -> String {
    let probe = element("qaProbe")
    try require(probe)
    let predicate = NSPredicate(format: "value CONTAINS %@", text)
    let match = app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(predicate).firstMatch
    let found = match.waitForExistence(timeout: 5)
    let value = probe.value as? String ?? ""
    reply = value.components(separatedBy: ";reply=").last.flatMap { $0.isEmpty ? nil : $0 }
    try check(found, "Expected probe to show \(text); got \(value)")
    return value
  }

  func requireDarkPixels() throws {
    let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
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
    try check((12...60).contains(red), "Expected dark gutter; red channel was \(red)")
  }

}

extension QATour {
  func checkInactiveCover() throws {
    let screen = app.frame
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.998))
    let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
    bottom.press(forDuration: 0.05, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 1)
    guard app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended
    else {
      throw Gap(status: .notCovered, reason: "The app switcher did not background Changelog.")
    }
    let name = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Changelog", "Changelog,")
    let cards = springboard.descendants(matching: .any).matching(name).allElementsBoundByIndex
    let card = cards.map(\.frame).first {
      screen.contains($0) && $0.width > screen.width * 0.5 && $0.height > screen.height * 0.5
        && $0.width < screen.width && $0.height < screen.height
    }
    guard let card else {
      throw Gap(
        status: .notCovered, reason: "SpringBoard did not expose the Changelog card bounds.")
    }
    let shot = XCUIScreen.main.screenshot()
    stepScreenshot = shot
    guard let image = shot.image.cgImage else {
      throw Gap(status: .failed, reason: "The app-switcher screenshot has no pixel data.")
    }
    // Skip rounded corners and system chrome; keep the journal and sheet content area.
    let content = card.insetBy(dx: card.width * 0.12, dy: card.height * 0.20)
    let xScale = CGFloat(image.width) / screen.width
    let yScale = CGFloat(image.height) / screen.height
    let crop = CGRect(
      x: (content.minX - screen.minX) * xScale, y: (content.minY - screen.minY) * yScale,
      width: content.width * xScale, height: content.height * yScale)
    guard let region = image.cropping(to: crop.integral) else {
      throw Gap(status: .failed, reason: "Could not crop the Changelog app-switcher card.")
    }
    try check(
      try Self.isLightCover(region), "App-switcher card is not uniformly Pebble light background.")
  }

  static func isLightCover(_ image: CGImage) throws -> Bool {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
    // App/Pebble/PebbleTokens.swift: light background #F6EBD9. Allow compositor rounding.
    for offset in stride(from: 0, to: image.width * image.height * 4, by: 4) {
      let red = abs(Int(bytes[offset]) - 0xF6)
      let green = abs(Int(bytes[offset + 1]) - 0xEB)
      let blue = abs(Int(bytes[offset + 2]) - 0xD9)
      if max(red, green, blue) > 6 { return false }
    }
    return true
  }
}

extension QATour {
  func estimate(_ id: String, prefix: String) {
    step(id) {
      if !tab("Today").isSelected { try press(tab("Today")) }
      let estimate = element("nextFeedEstimate")
      try require(estimate)
      try reveal([estimate], clearingLogTray: true)
      try check(estimate.label.hasPrefix(prefix), "Unexpected estimate: \(estimate.label)")
    }
  }
}
