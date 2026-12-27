import Core
import SwiftUI
import Testing
import UIKit

@MainActor
struct NextFeedAccessoryFaceTests {
  nonisolated static let comparisonWidths: [Int] = {
    let comparison = Pebble.NextFeedComparison()
    return [Int(comparison.narrow), Int(comparison.reference), 160, Int(comparison.wide)]
  }()

  private let now = Date(timeIntervalSince1970: 1_765_729_800)  // 2025-12-14 16:30 UTC.
  private let prefix = "Next feed estimate. "

  @Test func estimateAndKnownHistory() {
    let active = face(snapshot([bottle(ago: 125 * 60)], interval: 180))
    let time = (now + 55 * 60).formatted(clock())
    #expect(active.rows.map(\.glyph) == [.feed, .estimate])
    #expect(active.rows.first?.value == .duration("2h 05m", suffix: "ago"))
    #expect(active.rows.last?.glyph == .estimate)
    #expect(
      active.accessibilitySummary
        == prefix + "Last feed 2 hours 5 minutes ago. Estimated feed at \(time).")

    let none = face(snapshot([bottle(ago: 125 * 60)]))
    #expect(none.rows.last?.value == .words("No estimate"))
    #expect(none.accessibilitySummary == prefix + "Last feed 2 hours 5 minutes ago. No estimate.")
  }

  @Test func justNowAndFutureDates() {
    let recent = face(snapshot([bottle(ago: 59)]))
    #expect(recent.rows.first?.value == .words("just now"))
    #expect(recent.accessibilitySummary == prefix + "Last feed just now. No estimate.")

    let upcoming = face(snapshot([bottle(ago: -120)]))
    let date = now + 120
    let futureTime = date.formatted(clock())
    #expect(upcoming.rows.first?.glyph == .feed)
    #expect(upcoming.accessibilitySummary == prefix + "Last feed at \(futureTime). No estimate.")
    #expect(upcoming.rows.first?.value == .clock("4:32", period: "PM"))
  }

  @Test func runningHasNoEstimate() {
    let running = face(snapshot([bottle(ago: 125 * 60), nursing], interval: 180))
    #expect(running.rows.last?.value == .words("No estimate"))
    #expect(running.rows.first?.glyph == .running)
    #expect(running.rows.first?.value == .duration("12m", suffix: nil))
    #expect(running.accessibilitySummary == prefix + "Feed in progress, 12 minutes. No estimate.")
  }

  @Test func missingAndUnavailableStates() {
    for content in [CareWidgetContent.empty, snapshot([])] {
      let missing = face(content)
      #expect(missing.rows.map(\.value) == [.words("Not logged"), .words("No estimate")])
      #expect(missing.accessibilitySummary == prefix + "No feed logged. No estimate.")
    }
    for content in [CareWidgetContent.unavailable, .practiceUnavailable] {
      let unavailable = face(content)
      #expect(unavailable.rows.map(\.value) == [.words("Unavailable")])
      #expect(unavailable.accessibilitySummary == prefix + "Unavailable.")
    }
  }

  @Test func practiceShowsOnlyPracticeTimes() {
    let feed = face(snapshot([bottle(ago: 45 * 60)], interval: 180, practice: true))
    #expect(feed.rows.last?.value == .words("Practice"))
    #expect(feed.rows.first?.value == .duration("45m", suffix: "ago"))
    #expect(feed.accessibilitySummary == prefix + "Last feed 45 minutes ago. Practice.")
    let running = face(snapshot([nursing], interval: 180, practice: true))
    #expect(running.rows.last?.value == .words("Practice"))
    #expect(running.rows.first?.value == .duration("12m", suffix: nil))
    #expect(running.accessibilitySummary == prefix + "Feed in progress, 12 minutes. Practice.")
    for content in [CareWidgetContent.emptyDemo, snapshot([], practice: true)] {
      let empty = face(content)
      #expect(empty.rows.map(\.value) == [.words("Practice")])
      #expect(empty.accessibilitySummary == prefix + "Practice.")
    }
  }

  @Test func accessibilityAndRowsOmitCareDetailsAndJudgment() {
    let events = [
      bottle(ago: 125 * 60), CareEvent(date: now - 60, kind: .diaper(.mixed)),
      CareEvent(date: now - 60, kind: .note("synthetic note")),
    ]
    let idle = face(snapshot(events, interval: 180))
    let running = face(snapshot(events + [nursing], interval: 180))
    let forbidden: Set<String> = [
      "left", "right", "bottle", "wet", "dirty", "mixed", "ml", "oz", "formula", "note",
      "around", "due", "late", "overdue",
    ]
    for face in [idle, running] {
      let copy =
        [face.accessibilitySummary]
        + face.rows.compactMap { row in
          if case .words(let text) = row.value { return text }
          return nil
        }
      let words = copy.joined(separator: " ").lowercased().split { !$0.isLetter }.map(String.init)
      #expect(forbidden.isDisjoint(with: words))
    }
  }

}

extension NextFeedAccessoryFaceTests {
  @Test(arguments: ["en_US", "en_GB"], NextFeedAccessoryFaceTests.comparisonWidths)
  func rowsKeepClearGaps(locale: String, width: Int) throws {
    for height in [64, Int(Pebble.NextFeedComparison().height)] {
      try checkStates(locale: locale, width: width, height: height)
    }
  }

  @Test(arguments: ["en_US", "en_GB"])
  func rowsFitPhoneSizes(locale: String) throws {
    for phone in try WidgetSizes.proposals(for: \.rectangular) {
      let size = phone.rectangular.content
      try checkStates(locale: locale, width: Int(size[0]), height: Int(size[1]))
    }
  }

  private func checkStates(locale: String, width: Int, height: Int) throws {
    let afterMidnight = now + (7 * 60 + 33) * 60
    let is12Hour = locale == "en_US"
    let states: [(String, CareWidgetContent)] = [
      ("idle", snapshot([bottle(ago: 125 * 60)], interval: 165)),
      ("past", snapshot([bottle(ago: 190 * 60)], interval: 165)),
      ("future feed", snapshot([bottle(ago: -120)])),
      ("running", snapshot([nursing], interval: 180)),
      ("no estimate", snapshot([bottle(ago: 125 * 60)])),
      ("just now", snapshot([bottle(ago: 59)])),
      ("not logged", .empty),
      ("practice with history", snapshot([bottle(ago: 45 * 60)], practice: true)),
      ("practice only", .emptyDemo),
      ("demo", .demoMode),
      ("unavailable", .unavailable),
      ("practice unavailable", .practiceUnavailable),
    ]
    let faces =
      states.map { name, content in
        (
          name,
          NextFeedAccessoryFace(
            content: content, now: now, clockFormat: clock(locale), marksTextParts: true)
        )
      }
      + [14, 104].map { hours in
        let minutes = hours * 60 + 20
        let feed = CareEvent(
          date: afterMidnight - TimeInterval(minutes * 60), kind: .bottle(amount: nil))
        let face = NextFeedAccessoryFace(
          content: snapshot([feed], interval: minutes + 55), now: afterMidnight,
          clockFormat: clock(locale), marksTextParts: true)
        #expect(face.rows.first?.value == .duration("\(hours)h 20m", suffix: "ago"))
        #expect(
          face.rows.last?.value
            == .clock(is12Hour ? "12:58" : "00:58", period: is12Hour ? "AM" : nil))
        return ("\(hours)h 20m ago", face)
      }
    #expect(
      faces.first?.1.rows.last?.value
        == .clock(is12Hour ? "5:10" : "17:10", period: is12Hour ? "PM" : nil))
    for (state, face) in faces {
      try checkSizes(face, width: width, height: height, context: "\(state), \(locale)")
    }
  }

  private func checkSizes(
    _ face: NextFeedAccessoryFace, width: Int, height: Int, context: String
  ) throws {
    for typeSize in [DynamicTypeSize.large, .xLarge, .xxLarge] {
      var regular: [UInt8] = []
      for weight in [LegibilityWeight.regular, .bold] {
        let evidence = "\(context), \(width)×\(height) pt, \(typeSize), \(weight)"
        // Leave a transparent border so overflow is visible in the bitmap.
        let renderer = ImageRenderer(
          content: face.dynamicTypeSize(typeSize).environment(\.legibilityWeight, weight)
            .frame(width: CGFloat(width), height: CGFloat(height)).padding(8))
        renderer.scale = 2
        let image = try #require(renderer.cgImage, "\(evidence)")
        let pixels = try checkInk(
          image, width: width, height: height, face: face, context: evidence)
        if weight == .regular {
          regular = pixels
        } else {
          let changed = pixels != regular
          #expect(changed, "Bold Text did not change the rendering: \(evidence)")
        }
      }
    }
  }

  private func checkInk(
    _ image: CGImage, width: Int, height: Int, face: NextFeedAccessoryFace, context: String
  ) throws -> [UInt8] {
    let scale = 2
    let inset = 8 * scale
    let rows = face.rows
    try #require(
      image.width == width * scale + 2 * inset && image.height == height * scale + 2 * inset)
    let pixels = try WidgetRaster.rgba(image)
    let measurement = inkBounds(
      pixels, stride: image.width, width: width, height: height, rowCount: rows.count)
    let bounds = measurement.rows
    #expect(measurement.fits, "Ink outside a row: \(context)")
    for row in rows.indices {
      let parts = partCount(rows[row].value)
      #expect(bounds[row].keys.sorted() == Array(0...parts), "\(context), row \(row)")
      for part in 1...parts {
        let left = try #require(bounds[row][part - 1], "\(context), row \(row)")
        let right = try #require(bounds[row][part], "\(context), row \(row)")
        let gap = Self.gap(left, right)
        #expect(
          gap >= (part == 1 ? Self.labelGap * scale : 1),
          "\(context), row \(row), part \(part), gap \(gap)")
        if part == 1 {
          #expect(
            right.lowerBound >= 28 * scale, "Text starts before its column: \(context), row \(row)")
        }
      }
    }
    return pixels
  }

  /// Points between a glyph or label and its value, for the live face and the shipping fixture alike.
  private static let labelGap = 8

  private static func gap(_ left: ClosedRange<Int>, _ right: ClosedRange<Int>) -> Int {
    right.lowerBound - left.upperBound - 1
  }

  private func inkBounds(
    _ pixels: [UInt8], stride: Int, width: Int, height: Int, rowCount: Int
  ) -> (rows: [[Int: ClosedRange<Int>]], fits: Bool) {
    let scale = 2
    let inset = 8 * scale
    var bounds = Array(repeating: [Int: ClosedRange<Int>](), count: rowCount)
    var fits = true
    for scanline in 0..<(pixels.count / (4 * stride)) {
      for column in 0..<stride {
        let offset = (scanline * stride + column) * 4
        guard pixels[offset + 3] > 32 else { continue }
        let inkX = column - inset
        let inkY = scanline - inset
        fits = fits && inkX >= 0 && inkX < width * scale && inkY >= 0 && inkY < height * scale
        if rowCount == 2 { fits = fits && abs(inkY - height) >= 2 * scale }
        let row = rowCount == 2 && inkY >= height ? 1 : 0
        let channels =
          (pixels[offset] > 32 ? 1 : 0) | (pixels[offset + 1] > 32 ? 2 : 0)
          | (pixels[offset + 2] > 32 ? 4 : 0)
        let part = channels == 7 ? 0 : channels
        let range = bounds[row][part] ?? inkX...inkX
        bounds[row][part] = min(range.lowerBound, inkX)...max(range.upperBound, inkX)
      }
    }
    return (bounds, fits)
  }

  private func partCount(_ value: NextFeedAccessoryFace.Value) -> Int {
    switch value {
    case .duration(let duration, let suffix):
      duration.split(separator: " ").count * 2 + (suffix == nil ? 0 : 1)
    case .clock(_, let period): period == nil ? 1 : 2
    case .words: 1
    }
  }

  @Test func shippingLabelExtendsPastItsHalfAt147Points() {
    // Shipping row at xLarge: 16 pt glyph slot, 5 pt gap, fixed-size 14 pt label.
    let label = HStack(spacing: 5) {
      Color.clear.frame(width: 16, height: 16)
      Text("Last feed").font(.system(size: 14, weight: .semibold, design: .rounded)).fixedSize()
    }
    .fixedSize()
    let labelWidth = UIHostingController(rootView: label)
      .sizeThatFits(in: CGSize(width: 147, height: 72)).width
    let gap = 147.0 / 2 - labelWidth
    #expect(gap < 0, "Shipping label-to-value gap: \(gap) pt")
  }

  @Test func rasterCheckRejectsShippingMidpoint() throws {
    // #602's midpoint face: the fixed-size label can leave its half without affecting layout.
    let face = ViewThatFits(in: .horizontal) {
      shippingRows(label: 14, digits: 15, suffix: 12)
      shippingRows(label: 13, digits: 15, suffix: 12)
      shippingRows(label: 12, digits: 12, suffix: 10)
    }
    .frame(width: 147, height: 72, alignment: .leading)
    .padding(8)
    let renderer = ImageRenderer(content: face)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let bounds = try inkBounds(
      WidgetRaster.rgba(image), stride: image.width, width: 147, height: 72, rowCount: 2)
    let gaps = try bounds.rows.map { row in
      try Self.gap(#require(row[1]), #require(row[2]))
    }
    #expect(
      gaps.contains { $0 < Self.labelGap * 2 }, "Shipping label-to-value raster gaps: \(gaps) px")
  }

  private func shippingRows(label: CGFloat, digits: CGFloat, suffix: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      shippingRow("Last feed", label: label) {
        CareGlyph(name: "glyph-nurse", size: 14)
      } value: {
        CareTimeValue.text("14h 20m", digits)
        Text("ago").font(.system(size: suffix, weight: .semibold, design: .rounded))
      }
      shippingRow("Est. feed", label: label) {
        Circle().strokeBorder(style: StrokeStyle(lineWidth: 1.33, dash: [2.27, 1.73]))
          .frame(width: 13, height: 13)
      } value: {
        Text("12:58").font(.system(size: digits, weight: .bold, design: .rounded))
        Text("AM").font(.system(size: suffix, weight: .semibold, design: .rounded))
      }
    }
    .foregroundStyle(.white)
  }

  private func shippingRow<Glyph: View, Value: View>(
    _ title: String, label: CGFloat, @ViewBuilder glyph: () -> Glyph,
    @ViewBuilder value: () -> Value
  ) -> some View {
    HStack(spacing: 0) {
      HStack(spacing: 5) {
        glyph().frame(width: 16, height: 16)
        Text(title).font(.system(size: label, weight: .semibold, design: .rounded))
          .foregroundStyle(Color(.sRGB, red: 1, green: 0, blue: 0)).lineLimit(1).fixedSize()
      }
      .frame(width: 147.0 / 2, alignment: .leading)
      HStack(alignment: .firstTextBaseline, spacing: 3, content: value).monospacedDigit()
        .foregroundStyle(Color(.sRGB, red: 0, green: 1, blue: 0)).fixedSize()
    }
    .fixedSize(horizontal: true, vertical: false)
    .frame(maxHeight: .infinity)
  }

  @Test func pushIncludesOnlyRemainingCareKinds() {
    let care = ["ChangelogCareTimes", "ChangelogNextFeed"]
    let quickLog = "ChangelogQuickLog"
    let token = Data([1, 2, 3])
    for kind in care {
      #expect(CarePushHandler.token(token, placedKinds: [kind]) == token)
    }
    #expect(CarePushHandler.token(token, placedKinds: care + [quickLog]) == token)
    let retired = ["ChangelogLastFeed", "ChangelogLastDiaper"]
    #expect(CarePushHandler.token(token, placedKinds: retired + [quickLog]) == nil)
    #expect(CarePushHandler.token(token, placedKinds: []) == nil)
  }

  private func clock(_ locale: String = "en_US") -> Date.FormatStyle {
    Date.FormatStyle(locale: Locale(identifier: locale), timeZone: TimeZone(secondsFromGMT: 0)!)
      .hour().minute()
  }

  private var nursing: CareEvent { CareEvent(date: now - 720, kind: .nursingStart(side: .left)) }

  private func bottle(ago: TimeInterval) -> CareEvent {
    CareEvent(
      date: now - ago,
      kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula))
  }

  private func snapshot(
    _ events: [CareEvent], interval: Int = 0, practice: Bool = false
  ) -> CareWidgetContent {
    .ready(
      WidgetSnapshot(
        summary: Summary(events: events), generatedAt: now, intervalMinutes: interval,
        practice: practice))
  }

  private func face(_ content: CareWidgetContent) -> NextFeedAccessoryFace {
    NextFeedAccessoryFace(content: content, now: now, clockFormat: clock())
  }
}
