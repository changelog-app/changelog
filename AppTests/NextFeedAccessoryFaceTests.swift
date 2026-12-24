import Core
import SwiftUI
import Testing
import UIKit

@MainActor
struct NextFeedAccessoryFaceTests {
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

  @Test(arguments: ["en_US", "en_GB"], [140, 147, 160, 172])
  func rowsKeepClearGaps(locale: String, width: Int) throws {
    let afterMidnight = now + (7 * 60 + 33) * 60
    let longFeed = CareEvent(date: afterMidnight - 860 * 60, kind: .bottle(amount: nil))
    let long = NextFeedAccessoryFace(
      content: snapshot([longFeed], interval: 915), now: afterMidnight, clockFormat: clock(locale))
    let period: String? = locale == "en_US" ? "AM" : nil
    #expect(long.rows.first?.value == .duration("14h 20m", suffix: "ago"))
    #expect(long.rows.last?.value == .clock(period == nil ? "00:58" : "12:58", period: period))

    let states: [(String, CareWidgetContent)] = [
      ("idle", snapshot([bottle(ago: 125 * 60)], interval: 180)),
      ("running", snapshot([nursing], interval: 180)),
      ("no estimate", snapshot([bottle(ago: 125 * 60)])),
      ("just now", snapshot([bottle(ago: 59)])),
      ("not logged", .empty),
      ("practice with history", snapshot([bottle(ago: 45 * 60)], practice: true)),
      ("practice only", .emptyDemo),
      ("unavailable", .unavailable),
    ]
    let faces =
      states.map { name, content in
        (name, NextFeedAccessoryFace(content: content, now: now, clockFormat: clock(locale)))
      } + [("long", long)]
    for typeSize in [DynamicTypeSize.large, .xLarge, .xxLarge] {
      for weight in [LegibilityWeight.regular, .bold] {
        for (state, face) in faces {
          let context = "\(state), \(locale), \(width) pt, \(typeSize), \(weight)"
          // Leave a transparent border so overflow is visible in the bitmap.
          let renderer = ImageRenderer(
            content: face.dynamicTypeSize(typeSize).environment(\.legibilityWeight, weight)
              .frame(width: CGFloat(width), height: 72).padding(8))
          renderer.scale = 2
          let image = try #require(renderer.cgImage, "\(context)")
          try checkInk(image, width: width, rows: face.rows.count, context: context)
        }
      }
    }
  }

  private func checkInk(_ image: CGImage, width: Int, rows: Int, context: String) throws {
    let scale = 2
    let inset = 8 * scale
    let height = 72 * scale
    try #require(image.width == width * scale + 2 * inset && image.height == height + 2 * inset)
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes in
      guard
        let bitmap = CGContext(
          data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue
        )
      else { return false }
      bitmap.draw(
        image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
      return true
    }
    try #require(drawn)

    var glyphEnd = [Int](repeating: -1, count: rows)
    var textStart = [Int](repeating: Int.max, count: rows)
    var fits = true
    for scanline in 0..<image.height {
      for column in 0..<image.width where pixels[(scanline * image.width + column) * 4 + 3] > 32 {
        let inkX = column - inset
        let inkY = scanline - inset
        fits = fits && inkX >= 0 && inkX < width * scale && inkY >= 0 && inkY < height
        if rows == 2 { fits = fits && abs(inkY - height / 2) >= 2 * scale }
        let row = rows == 2 && inkY >= height / 2 ? 1 : 0
        if inkX < 20 * scale {
          glyphEnd[row] = max(glyphEnd[row], inkX)
        } else {
          textStart[row] = min(textStart[row], inkX)
        }
      }
    }
    #expect(fits, "Ink outside a row: \(context)")
    for row in 0..<rows {
      try #require(glyphEnd[row] >= 0 && textStart[row] != Int.max, "\(context), row \(row)")
      let gap = textStart[row] - glyphEnd[row] - 1
      #expect(gap >= 8 * scale, "Glyph to text gap: \(Double(gap) / 2) pt, \(context), row \(row)")
      #expect(textStart[row] >= 28 * scale, "Text starts before its column: \(context), row \(row)")
    }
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
