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
    #expect(active.rows.map(\.label) == ["Last feed", "Est. feed"])
    #expect(active.rows.first?.value == .duration("2h 05m", suffix: "ago"))
    #expect(active.rows.last?.glyph == .estimate)
    #expect(
      active.accessibilitySummary
        == prefix + "Last feed 2 hours 5 minutes ago. Estimated feed at \(time).")

    let none = face(snapshot([bottle(ago: 125 * 60)]))
    #expect(none.rows.map(\.label) == ["Last feed", "No estimate"])
    #expect(none.accessibilitySummary == prefix + "Last feed 2 hours 5 minutes ago. No estimate.")
  }

  @Test func justNowAndFutureDates() {
    let recent = face(snapshot([bottle(ago: 59)]))
    #expect(recent.rows.first?.value == .words("just now"))
    #expect(recent.accessibilitySummary == prefix + "Last feed just now. No estimate.")

    let upcoming = face(snapshot([bottle(ago: -120)]))
    let date = now + 120
    let futureTime = date.formatted(clock())
    #expect(upcoming.rows.first?.label == "Last feed")
    #expect(upcoming.accessibilitySummary == prefix + "Last feed at \(futureTime). No estimate.")
    #expect(upcoming.rows.first?.value == .clock("4:32", period: "PM"))
  }

  @Test func runningHasNoEstimate() {
    let running = face(snapshot([bottle(ago: 125 * 60), nursing], interval: 180))
    #expect(running.rows.map(\.label) == ["Feeding", "No estimate"])
    #expect(running.rows.first?.glyph == .running)
    #expect(running.rows.first?.value == .duration("12m", suffix: nil))
    #expect(running.accessibilitySummary == prefix + "Feed in progress, 12 minutes. No estimate.")
  }

  @Test func missingAndUnavailableStates() {
    for content in [CareWidgetContent.empty, snapshot([])] {
      let missing = face(content)
      #expect(missing.rows.map(\.label) == ["Not logged", "No estimate"])
      #expect(missing.accessibilitySummary == prefix + "No feed logged. No estimate.")
    }
    for content in [CareWidgetContent.unavailable, .practiceUnavailable] {
      let unavailable = face(content)
      #expect(unavailable.rows.map(\.label) == ["Unavailable"])
      #expect(unavailable.accessibilitySummary == prefix + "Unavailable.")
    }
  }

  @Test func practiceShowsOnlyPracticeTimes() {
    let feed = face(snapshot([bottle(ago: 45 * 60)], interval: 180, practice: true))
    #expect(feed.rows.map(\.label) == ["Last feed", "Practice"])
    #expect(feed.rows.first?.value == .duration("45m", suffix: "ago"))
    #expect(feed.accessibilitySummary == prefix + "Last feed 45 minutes ago. Practice.")
    let running = face(snapshot([nursing], interval: 180, practice: true))
    #expect(running.rows.map(\.label) == ["Feeding", "Practice"])
    #expect(running.rows.first?.value == .duration("12m", suffix: nil))
    #expect(running.accessibilitySummary == prefix + "Feed in progress, 12 minutes. Practice.")
    for content in [CareWidgetContent.emptyDemo, snapshot([], practice: true)] {
      let empty = face(content)
      #expect(empty.rows.map(\.label) == ["Practice"])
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
      let copy = [face.accessibilitySummary] + face.rows.map(\.label)
      let words = copy.joined(separator: " ").lowercased().split { !$0.isLetter }.map(String.init)
      #expect(forbidden.isDisjoint(with: words))
    }
  }

  @Test(arguments: ["en_US", "en_GB"], [true, false])
  func referenceRowsFitRectangle(locale: String, xxLarge: Bool) {
    let date = now + (xxLarge ? -284 * 60 : -15 * 60)
    let age = xxLarge ? 108 : 860
    let interval = xxLarge ? 180 : 915
    let is12Hour = locale == "en_US"
    let time = xxLarge ? "12:58" : (is12Hour ? "5:10" : "17:10")
    let feed = CareEvent(date: date - TimeInterval(age * 60), kind: .bottle(amount: nil))
    let result = NextFeedAccessoryFace(
      content: snapshot([feed], interval: interval), now: date, clockFormat: clock(locale))
    #expect(result.rows.last?.value == .clock(time, period: is12Hour ? "PM" : nil))
    let typeSize: DynamicTypeSize = xxLarge ? .xxLarge : .large
    let rows = result.preferredRows(midpoint: 80, typeSize: typeSize)
      .fixedSize().dynamicTypeSize(typeSize)
    let rectangle = CGSize(width: 160, height: 72)
    let size = UIHostingController(rootView: rows).sizeThatFits(in: rectangle)
    #expect(size.width > 80 && size.width <= rectangle.width, "Measured size: \(size)")
    #expect(size.height > 0 && size.height <= rectangle.height, "Measured size: \(size)")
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
