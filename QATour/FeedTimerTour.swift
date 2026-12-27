import Foundation
import Vision

// The simulator's Lock Screen reader compiles this same parser without XCTest.
struct TimerReading {
  let text: String
  /// Screen point, normalized, top-left origin: a tap target.
  let center: CGPoint
  /// Same-row tolerance: 1% of the region Vision read.
  var row: CGFloat = 0.01
  /// Right edge on screen, and stroke width as a share of the text's height. Times only.
  var right: CGFloat = 0
  var stroke: CGFloat = 0

  /// What a miss reports: the text, and for a time what `styled` measured.
  var measured: String {
    guard stroke > 0 else { return text }
    let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
    return "\(text) (stroke \(Double(stroke).formatted(style)), right \(Double(right).formatted(style)))"
  }

  static let islandRegion = CGRect(x: 0, y: 0.67, width: 1, height: 0.29)

  /// Vision boxes are normalized to the region of interest, bottom-left origin (run 51417535923: the Switch
  /// side tap went to y 0.34 of the Island region instead of 0.14 of the screen).
  static func screen(_ box: CGRect, in region: CGRect) -> CGPoint {
    CGPoint(
      x: region.minX + box.midX * region.width,
      y: 1 - (region.minY + box.midY * region.height))
  }

  static func read(_ image: CGImage, island: Bool) throws -> [Self] {
    let request = VNRecognizeTextRequest()
    let region = island ? islandRegion : CGRect(x: 0, y: 0, width: 1, height: 1)
    if island { request.regionOfInterest = region }
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
      .compactMap { line in
        guard let candidate = line.topCandidates(1).first else { return nil }
        let text = candidate.string
        var box = line.boundingBox
        // Vision can group both buttons on one line. Tap the word, not the line midpoint.
        if let range = text.range(of: island ? "Switch" : "Stop") {
          box = (try? candidate.boundingBox(for: range))?.boundingBox ?? box
        }
        var reading = Self(text: text, center: screen(box, in: region), row: 0.015 * region.height)
        reading.right = region.minX + line.boundingBox.maxX * region.width
        if minutes(in: [reading]) != nil {
          let area = line.boundingBox
          let corner = screen(CGRect(x: area.minX, y: area.maxY, width: 0, height: 0), in: region)
          let size = CGSize(width: area.width * region.width, height: area.height * region.height)
          reading.stroke = stroke(in: CGRect(origin: corner, size: size), of: image)
        }
        return reading
      }
  }

  /// The median run of text pixels across the middle of the text. Light is about 0.10, bold 0.15 (#568: iOS dropped
  /// the bold on the real surfaces, and the in-app boards couldn't show it).
  private static func stroke(in box: CGRect, of image: CGImage) -> CGFloat {
    let width = CGFloat(image.width), height = CGFloat(image.height)
    let area = CGRect(
      x: box.minX * width, y: box.minY * height, width: box.width * width, height: box.height * height)
    guard let crop = image.cropping(to: area.integral) else { return 0 }
    let columns = crop.width, rows = crop.height
    var pixels = [UInt8](repeating: 0, count: columns * rows)
    pixels.withUnsafeMutableBytes { bytes in
      CGContext(
        data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
        .draw(crop, in: CGRect(x: 0, y: 0, width: columns, height: rows))
    }
    guard let low = pixels.min(), let high = pixels.max(), high - low > 60 else { return 0 }
    let middle = low + (high - low) / 2
    let lightGround = pixels.sorted()[pixels.count / 2] > middle
    var runs: [Int] = []
    for row in rows * 3 / 10..<rows * 7 / 10 {
      let line = pixels[row * columns..<(row + 1) * columns]
      runs += line.split { ($0 > middle) == lightGround }.map(\.count)
    }
    return runs.isEmpty ? 0 : CGFloat(runs.sorted()[runs.count / 2]) / CGFloat(rows)
  }

  /// Bold on both cards. On Nursing it also ends at the card's edge, right of the word on the Stop button.
  static func styled(_ card: ArraySlice<Self>, nursing: Bool) -> Bool {
    guard let time = card.first(where: { minutes(in: [$0]) != nil }),
      let stop = card.first(where: { $0.text.contains("Stop") })
    else { return false }
    return time.stroke > 0.13 && (!nursing || time.right > stop.right)
  }

  static func card(_ kind: String, in lines: [Self]) -> ArraySlice<Self> {
    guard let index = lines.firstIndex(where: { $0.text.contains(kind) }) else { return [] }
    // The larger minute digits can sort just above "Nursing" on the same row.
    let start = rowStart(index, in: lines)
    let other = kind == "Nursing" ? "Pumping" : "Nursing"
    let next = lines[index...].firstIndex { $0.text.contains(other) }
    return lines[start..<(next.map { rowStart($0, in: lines) } ?? lines.endIndex)]
  }

  private static func rowStart(_ index: Int, in lines: [Self]) -> Int {
    let top = lines[index].center.y - lines[index].row
    return lines[..<index].lastIndex { $0.center.y < top }.map { $0 + 1 } ?? 0
  }

  static func minutes(in lines: ArraySlice<Self>) -> Int? {
    for line in lines {
      let text = line.text.replacing(/\s+/, with: " ")
      if text.contains("under 1min") { return 0 }
      if text.contains("-") || text.contains("−") { continue }
      // Vision reads the Island's rounded 0 as O (run 51495711350: "Om").
      if let match = text.firstMatch(of: /\b([0-9]+) ?h(?: ?([0-9O]+) ?m(?:in)?)?\b/) {
        guard let hours = Int(match.1), hours < 1_000,
          let minutes = Int((match.2 ?? "0").replacing("O", with: "0")), minutes < 60
        else { return nil }
        return hours * 60 + minutes
      }
      if let match = text.firstMatch(of: /\b([0-9O]+) ?m(?:in)?\b/) {
        return Int(match.1.replacing("O", with: "0"))
      }
    }
    return nil
  }

  /// The side in the title: on its line, wrapped under "Nursing," or read as one line with the time.
  static func side(in card: ArraySlice<Self>) -> String? {
    let text = card.map(\.text).joined(separator: " ")
    return text.firstMatch(of: /\b(left|right|both)\s+sides?\b/).map { String($0.1) }
  }

  static func valid(_ card: ArraySlice<Self>, nursing: Bool, side: String? = nil) -> Bool {
    let text = card.map(\.text).joined(separator: " ")
    return minutes(in: card) != nil && Self.side(in: card) == side && text.contains("Stop")
      && text.contains("Switch side") == nursing && !text.contains("Switched")
  }
}

#if !LOCK_PROOF
  import XCTest

  final class FeedTimerTour: XCTestCase {
    @MainActor
    func testExpandedIsland() async throws {
      let env = ProcessInfo.processInfo.environment
      try XCTSkipUnless(
        env["FRESH_TIMER_SIMULATOR"] == "1", "Requires the disposable screens simulator.")
      let output = URL(fileURLWithPath: try XCTUnwrap(env["TIMER_SHOTS"]), isDirectory: true)
      continueAfterFailure = false
      let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      XCUIDevice.shared.appearance = .light
      let app = try await scriptLaunchedApp(handshake: output)
      XCTAssertTrue(
        app.staticTexts["Nothing here yet. Your first entry starts the day."].waitForExistence(
          timeout: 30))
      // One app's activities share the Island by relevance: Nursing (100) over Pumping (50). Pumping alone first;
      // with both running the Island shows Nursing and the Lock Screen both.
      start("Pumping", in: app, on: board)
      for mode in ["light", "dark"] {
        XCUIDevice.shared.appearance = mode == "dark" ? .dark : .light
        _ = try await capture("Pumping", on: board, to: output, name: "\(mode)-pump-island")
      }
      XCUIDevice.shared.appearance = .light
      app.activate()
      start("Nursing", in: app, on: board)
      // Leave the app undisturbed after Home before querying its state.
      try await Task.sleep(for: .seconds(10))
      if !app.wait(for: .runningBackgroundSuspended, timeout: 35) {
        try XCUIScreen.main.screenshot().pngRepresentation.write(
          to: output.appending(path: "suspension-timeout.png"))
        XCTFail("Expected suspension after Home. App: \(app.state), SpringBoard: \(board.state)")
        return
      }
      let first = try await capture("Nursing", on: board, to: output, side: "left", name: "before-rollover")
      try await Task.sleep(for: .seconds(61))
      XCTAssertEqual(app.state, .runningBackgroundSuspended)
      let light = try await capture("Nursing", on: board, to: output, side: "left", name: "light-live-island")
      XCTAssertGreaterThan(
        try XCTUnwrap(TimerReading.minutes(in: light)),
        try XCTUnwrap(TimerReading.minutes(in: first)))
      try await checkSwitch(light, on: board, to: output)
      XCUIDevice.shared.appearance = .dark
      _ = try await capture("Nursing", on: board, to: output, side: "right", name: "dark-live-island")
      // Keep both activities running. The host locks and wakes this same simulator.
    }

    /// #598: testmanagerd holds a "Developer testing" assertion on an app it launches until the test ends, so
    /// that app never suspends (run 51351971527). The capture script launches it with `simctl` on request and
    /// passes the QA arguments; the test only attaches.
    @MainActor
    private func scriptLaunchedApp(handshake output: URL) async throws -> XCUIApplication {
      let launched = output.appending(path: "launched")
      try Data().write(to: output.appending(path: "launch-request"))
      for _ in 0..<120 where !FileManager.default.fileExists(atPath: launched.path) {
        try await Task.sleep(for: .seconds(1))
      }
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: launched.path),
        "The capture script never launched the app.")
      let app = XCUIApplication(bundleIdentifier: "com.kivarsha.changelog")
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
      return app
    }

    @MainActor
    private func start(_ kind: String, in app: XCUIApplication, on board: XCUIApplication) {
      let nursing = kind == "Nursing"
      let start = app.buttons[nursing ? "logNursing" : "logPump"]
      XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 30))
      start.tap()
      let choice = app.buttons[nursing ? "Left" : "Start pumping"]
      XCTAssertTrue(choice.waitForExistence(timeout: 10))
      choice.tap()
      allowTimerIfPrompted(on: board)
      XCTAssertTrue(app.buttons["stop\(kind)"].waitForExistence(timeout: 30))
      if nursing {
        let active = app.staticTexts.matching(identifier: "qaTimerStatus")
          .matching(NSPredicate(format: "value == %@", "active")).firstMatch
        XCTAssertTrue(
          active.waitForExistence(timeout: 30), "ActivityKit did not start the saved feed timer.")
      }
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(board.wait(for: .runningForeground, timeout: 10))
      allowTimerIfPrompted(on: board)
    }

    @MainActor
    private func capture(
      _ kind: String, on board: XCUIApplication, to output: URL, side: String? = nil, name: String
    ) async throws -> ArraySlice<TimerReading> {
      let began = ContinuousClock.now
      var frames: [(shot: XCUIScreenshot, label: String)] = []
      var seen = ""
      for press in 0..<3 {
        for attempt in 0..<4 {
          let shot = XCUIScreen.main.screenshot()
          let elapsed = Int((ContinuousClock.now - began) / .milliseconds(1))
          frames.append((shot, "press\(press)-read\(attempt)-\(elapsed)ms"))
          let lines = try TimerReading.read(XCTUnwrap(shot.image.cgImage), island: true)
          let card = TimerReading.card(kind, in: lines)
          let nursing = kind == "Nursing"
          seen = lines.map(\.measured).joined(separator: " | ")
          if TimerReading.valid(card, nursing: nursing, side: side),
            TimerReading.styled(card, nursing: nursing) {
            try shot.pngRepresentation.write(to: output.appending(path: "\(name).png"))
            return card
          }
          if attempt == 0 {
            board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.033)).press(forDuration: 1)
          }
          try await Task.sleep(for: .milliseconds(350))
        }
      }
      for (shot, label) in frames {
        try shot.pngRepresentation.write(to: output.appending(path: "\(name)-\(label).png"))
      }
      let missing = "\(kind), side \(side ?? "none"), actions, or a bold time in its place"
      XCTFail("Expanded Island missing \(missing): \(name). Read: \(seen)")
      return []
    }

    @MainActor
    private func checkSwitch(
      _ card: ArraySlice<TimerReading>, on board: XCUIApplication, to output: URL
    ) async throws {
      let point = try XCTUnwrap(card.first { $0.text.contains("Switch") }).center
      let tapped = ContinuousClock.now
      board.coordinate(withNormalizedOffset: CGVector(dx: point.x, dy: point.y)).tap()
      // Collect frames before running Vision: at least 15 s, usually 25. The label lasts six seconds here and can
      // start late (run 51969516587: a slow runner woke the app 10.7 s after the tap).
      var frames: [(shot: XCUIScreenshot, elapsed: Int)] = []
      for _ in 0..<30 {
        let shot = XCUIScreen.main.screenshot()
        frames.append((shot, Int((ContinuousClock.now - tapped) / .milliseconds(1))))
        try await Task.sleep(for: .milliseconds(500))
      }
      for (shot, elapsed) in frames {
        let lines = try TimerReading.read(XCTUnwrap(shot.image.cgImage), island: true)
        let nursing = TimerReading.card("Nursing", in: lines)
        if nursing.contains(where: { $0.text.contains("Switched") }) {
          print("Switch side showed Switched \(elapsed) ms after the tap.")
          try shot.pngRepresentation.write(to: output.appending(path: "switched.png"))
          XCTAssertEqual(TimerReading.side(in: nursing), "right")
          XCTAssertEqual(board.state, .runningForeground)
          _ = try await capture("Nursing", on: board, to: output, side: "right", name: "switch-restored")
          return
        }
      }
      for (shot, elapsed) in frames {
        try shot.pngRepresentation.write(to: output.appending(path: "switch-frame-\(elapsed)ms.png"))
      }
      XCTFail("Switch side never showed Switched on SpringBoard.")
    }

    func testTimerReadingRequiresMatchingKindMinutesAndActions() {
      func lines(_ text: [String]) -> [TimerReading] {
        text.enumerated().map { TimerReading(text: $1, center: CGPoint(x: 0, y: CGFloat($0) / 10)) }
      }
      let both = lines([
        "9:41", "Nursing", "under 1min", "Switch side Stop", "Pumping 2h 30m", "Stop",
      ])
      let nursing = TimerReading.card("Nursing", in: both)
      let pump = TimerReading.card("Pumping", in: both)
      XCTAssertTrue(TimerReading.valid(nursing, nursing: true))
      XCTAssertTrue(TimerReading.valid(pump, nursing: false))
      XCTAssertEqual(TimerReading.minutes(in: nursing), 0)
      XCTAssertEqual(TimerReading.minutes(in: pump), 150)
      XCTAssertEqual(TimerReading.minutes(in: lines(["2h 30min"])[...]), 150)
      let tap = TimerReading.screen(
        CGRect(x: 0.2, y: 0.6, width: 0.2, height: 0.11), in: TimerReading.islandRegion)
      // Switch side's row on screen, not 0.34 of the Island region.
      XCTAssertEqual(tap.x, 0.3, accuracy: 0.001)
      XCTAssertEqual(tap.y, 0.14, accuracy: 0.001)
      XCTAssertEqual(TimerReading.minutes(in: lines(["1 m"])[...]), 1)
      XCTAssertTrue(TimerReading.valid(lines(["Pumping", "• Stop", "Om"])[...], nursing: false))
      XCTAssertEqual(TimerReading.minutes(in: lines(["1Om"])[...]), 10)
      XCTAssertEqual(TimerReading.minutes(in: lines(["1h 3Om"])[...]), 90)
      XCTAssertNil(TimerReading.minutes(in: lines(["−1m"])[...]))
      XCTAssertNil(TimerReading.minutes(in: lines(["Nursing", "0:17"])[...]))
      for (right, stroke, styled) in [(0.91, 0.16, true), (0.49, 0.16, false), (0.91, 0.1, false)] {
        var card = lines(["Nursing", "5m", "Switch side", "Stop"])
        card[1].right = right
        card[1].stroke = stroke
        card[3].right = 0.84
        XCTAssertEqual(TimerReading.styled(card[...], nursing: true), styled)
      }
      XCTAssertFalse(TimerReading.valid(nursing, nursing: false))
      XCTAssertFalse(TimerReading.valid(pump, nursing: true))
      XCTAssertTrue(TimerReading.card("Nursing", in: Array(pump)).isEmpty)
      for text in [
        ["Nursing, left side", "5m"], ["Nursing,", "5m", "left side"], ["Nursing, left side 5m"],
        ["Nursing left side", "5m"],
      ] {
        let card = TimerReading.card(
          "Nursing", in: lines(text + ["Switch side Stop", "Pumping", "right side", "7m", "Stop"]))
        XCTAssertTrue(TimerReading.valid(card, nursing: true, side: "left"), "\(text)")
        XCTAssertFalse(TimerReading.valid(card, nursing: true, side: "right"), "\(text)")
        XCTAssertFalse(TimerReading.valid(card, nursing: true), "\(text)")
      }
      let row = ["0m", "Nursing"].map { TimerReading(text: $0, center: .zero) }
      XCTAssertEqual(TimerReading.minutes(in: TimerReading.card("Nursing", in: row)), 0)
    }

    @MainActor
    private func allowTimerIfPrompted(on board: XCUIApplication) {
      let title = NSPredicate(
        format: "label CONTAINS[c] 'Live Activit' AND label CONTAINS[c] 'Changelog'")
      let prompt = board.descendants(matching: .any).matching(title).firstMatch
      guard prompt.waitForExistence(timeout: 2) else { return }
      let buttons = board.buttons.matching(
        NSPredicate(format: "label IN %@", ["Allow", "Always Allow"]))
      if buttons.count == 1, buttons.firstMatch.isHittable { buttons.firstMatch.tap() }
    }
  }
#endif
