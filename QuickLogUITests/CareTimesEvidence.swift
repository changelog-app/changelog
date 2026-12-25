import UIKit
import Vision
import XCTest

/// Plan #570 evidence: the mockup boards and fit probes of `App/QACareTimesBoard.swift`.
@MainActor
extension XCTestCase {
  func captureCareTimeHeads(in app: XCUIApplication) throws {
    let long = "12 hours 59 minutes ago"
    let pair = "2 hours 21 minutes ago"
    // (face, feed speech lead, feed time, diaper time) beyond the first row of each board.
    let panels = [
      "short": [
        ("pair-small", "Last feed", pair, pair), ("pair-rectangular", "Last feed", pair, pair),
        ("nursing-medium", "Nursing, left side", "2 hours 21 minutes elapsed", pair),
        ("pair-large", "Last feed", pair, pair),
        ("first-small", "Last feed", "just now", "not logged"),
        ("first-rectangular", "Last feed", "just now", "not logged"),
        ("first-medium", "Last feed", "just now", "not logged"),
      ],
      "long": [
        ("xx-small", "Last feed", long, "12 minutes ago"),
        ("xx-rectangular", "Last feed", long, "12 minutes ago"),
        ("mixed-medium", "Last feed", long, "12 minutes ago"),
        ("mixed-large", "Last feed", long, "12 minutes ago"),
        ("practice", "Practice. Last feed", long, long), ("standby", "Last feed", long, long),
      ],
    ]
    for mode in ["light", "dark"] {
      for (state, feed, diaper) in [
        ("short", "45 minutes ago", "12 minutes ago"), ("long", long, long),
      ] {
        launchCareTimesBoard(app, state: state, mode: mode)
        let first = ["small", "medium", "large", "rectangular"].map {
          ($0, "Last feed", feed, diaper)
        }
        for (id, lead, feed, diaper) in first + (panels[state] ?? []) {
          let labels = careTimesLabels(app, id)
          XCTAssertTrue(spoken(labels, lead, feed), "\(id) feed: \(labels)")
          XCTAssertTrue(spoken(labels, "Last diaper", diaper), "\(id) diaper: \(labels)")
        }
        if state == "long" {
          // Plan #570 step 7: Practice once. XCUITest also lists the capsule's hidden text.
          let practice = careTimesLabels(app, "practice").filter { $0.contains("Last ") }
            .joined(separator: " ")
          XCTAssertEqual(practice.components(separatedBy: "Practice").count, 2, practice)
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

  private func careTimesLabels(_ app: XCUIApplication, _ id: String) -> [String] {
    let face = careTimesElement(app, id)
    return [face.label] + face.descendants(matching: .any).allElementsBoundByIndex.map(\.label)
  }

  /// One sentence names the event, then its time: "Last diaper, wet, 12 minutes ago".
  private func spoken(_ labels: [String], _ lead: String, _ time: String) -> Bool {
    labels.contains { $0.range(of: "\(lead)[^.]*, \(time)", options: .regularExpression) != nil }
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
      ("full", ["12h59m"], ["45m"]), ("scaled", ["12h59m"], ["45m"]), ("hours", ["12h"], ["45m"]),
      ("swapped", ["45m"], ["12h"]), ("status", ["justnow"], ["notlogged"]),
      ("board", ["12h59m"], ["12h59m"]),
      // A Lock Screen gives about 147 pt: whole hours from ten hours up, minutes always below.
      ("native", ["12h"], ["12h"]), ("widest", ["8h58m"], ["8h58m"]),
      ("widest-xx", ["8h58m"], ["8h58m"]), ("narrow", ["8h58m"], ["8h58m"]),
      ("narrow-xx", ["8h58m"], ["8h58m"]),
      ("hours-xx", ["12h"], ["45m"]),
    ] {
      let face = careTimesElement(app, id)
      let image = try XCTUnwrap(face.screenshot().image.cgImage)
      let scale = CGFloat(image.width) / face.frame.width
      let half = CGFloat(image.width) / 2
      let top = CGFloat(image.height) - 28 * scale  // Times sit below the day line.
      for (column, expected) in [(0, feed), (1, diaper)] {
        let left = CGFloat(column) * half
        let glyph = CGRect(x: left, y: top, width: 16 * scale, height: 28 * scale).integral
        try checkCareTimesGlyph(image, in: glyph, id: "\(id) column \(column)")
        let value = CGRect(
          x: left + 20 * scale, y: top, width: half - 20 * scale, height: 28 * scale
        ).integral
        let width = try careTimesTextWidth(
          image, in: value, expected: expected, probe: "\(id) column \(column)")
        if column == 0 { widths[id] = width }
      }
      // Speech keeps full minutes, whatever the face shows.
      let spoken = [
        "12h": "12 hours 59", "12h59m": "12 hours 59", "8h58m": "8 hours 58", "45m": "45",
      ]
      for (lead, shown) in [("Last feed", feed), ("Last diaper", diaper)] {
        guard let time = spoken[shown[0]] else { continue }
        XCTAssertTrue(face.label.contains("\(lead), \(time) minutes ago."), "\(id): \(face.label)")
      }
    }
    XCTAssertGreaterThan(try XCTUnwrap(widths["full"]), try XCTUnwrap(widths["scaled"]))
    try checkSmallStatus(in: app)
  }

  /// Plan #570: at xxLarge the narrowest half, Small's, wraps status text between words.
  private func checkSmallStatus(in app: XCUIApplication) throws {
    let face = careTimesElement(app, "status-small")
    let image = try XCTUnwrap(face.screenshot().image.cgImage)
    let top = try XCTUnwrap(
      image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.height / 2)))
    // Feed half first, then each half top to bottom (Vision's origin is bottom-left).
    func order(_ line: VNRecognizedTextObservation) -> (Int, CGFloat) {
      (line.boundingBox.midX < 0.5 ? 0 : 1, -line.boundingBox.midY)
    }
    let lines = try careTimesTextLines(top).sorted { order($0) < order($1) }
    let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined()
      .lowercased().filter { !$0.isWhitespace }
    XCTAssertTrue(
      text.contains("justnow") && text.contains("notlogged") && !text.contains("…")
        && !text.contains("..."), "Small xxLarge status read \(text)")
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
    _ image: CGImage, in rect: CGRect, expected: [String], probe: String
  ) throws -> CGFloat {
    let value = try XCTUnwrap(image.cropping(to: rect))
    // Vision needs room around the text: a tight crop three times the size read one clear "45m" right 2 times in 25
    // on iOS 27.3, these two 25 of 25. It can still confuse the half-size "h" with "n".
    let margin: CGFloat = 40
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let padded = [2, 4].map { (factor: CGFloat) in
      let canvas = CGRect(origin: .zero, size: rect.insetBy(dx: -margin, dy: -margin).size)
      return UIGraphicsImageRenderer(
        size: CGSize(width: canvas.width * factor, height: canvas.height * factor), format: format
      ).image { context in
        context.cgContext.scaleBy(x: factor, y: factor)
        UIColor(white: 0.9, alpha: 1).setFill()  // The probe's tile.
        context.fill(canvas)
        UIImage(cgImage: value).draw(in: canvas.insetBy(dx: margin, dy: margin))
      }
    }
    let normalized: (String) -> String = { reading in
      reading.lowercased().filter { !$0.isWhitespace }
        .replacingOccurrences(
          of: #"(?<=[0-9])n(?=[0-9]|$)"#, with: "h", options: .regularExpression)
    }
    var readings: [[String]] = []
    for candidate in padded.compactMap(\.cgImage) {
      let lines = try careTimesTextLines(candidate)
      guard lines.count == 1, let line = lines.first else {
        readings += lines.map { $0.topCandidates(1).map(\.string) }
        continue
      }
      let alternatives = line.topCandidates(5).map(\.string)
      if alternatives.contains(where: { expected.contains(normalized($0)) }) {
        return line.boundingBox.width * (rect.width + 2 * margin)
      }
      readings.append(alternatives)
    }
    let attachment = XCTAttachment(image: padded[0])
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
}
