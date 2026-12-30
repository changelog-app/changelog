import Core
import SwiftUI
import Testing
import WidgetKit

/// The estimate from its own minute on (`docs/design/around-now-addendum.md`).
@MainActor
struct AroundNowTests {
  // Monday, January 5, 2026, 11:10 AM in New York.
  private let feed = Date(timeIntervalSince1970: 1_767_629_400)

  private func bottle(_ date: Date) -> CareEvent {
    CareEvent(date: date, kind: .bottle(amount: nil))
  }

  private func copy(
    minutes: Double, zone: String = "America/New_York", preference: EstimatePreference = .fixed(180)
  ) throws -> EstimateDetailsCopy {
    let timeZone = try #require(TimeZone(identifier: zone))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let now = feed + minutes * 60
    return EstimateDetailsCopy(
      result: Summary(events: [bottle(feed)]).nextFeedEstimate(
        preference: preference, now: now, calendar: calendar),
      now: now, calendar: calendar, timeZone: timeZone, fallbackSource: .defaultInterval,
      locale: Locale(identifier: "en_US"))
  }

  private func read(_ text: Text?) throws -> String {
    try #require(text)._resolveText(in: EnvironmentValues())
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  @Test func cardFollowsTheClockThroughEveryState() throws {
    let source = "Every 3h, from your setting."
    for (minutes, time, detail) in [
      (179.0, "2:10 PM", source), (180, "now", source), (269, "now", source),
      (270, "now", "No feed logged since 11:10 AM"),
      (1440, "now", "No feed logged since Jan 5 at 11:10 AM"),
    ] {
      let copy = try copy(minutes: minutes)
      #expect(try read(copy.cardTitle) == "Next feed estimate: around \(time)")
      #expect(try read(copy.footnote()) == detail)
      #expect(try read(copy.heading) == "Around 2:10 PM")
    }
    let fallback = try copy(minutes: 200, preference: .automatic(fallbackMinutes: 180))
    #expect(try read(fallback.footnote()) == "Using 3h as a fallback.")
  }

  @Test func voiceOverReadsTitleThenFullDate() throws {
    #expect(
      try read(copy(minutes: 1440).cardLabel)
        == "Next feed estimate: around now. No feed logged since January 5 at 11:10 AM")
  }

  @Test func anotherTimeZoneMovesTheClockAndItsDate() throws {
    let tokyo = try copy(minutes: 300, zone: "Asia/Tokyo")
    #expect(try read(tokyo.footnote()) == "No feed logged since 1:10 AM")
    let midnight = try copy(minutes: 23 * 60, zone: "Asia/Tokyo")
    #expect(try read(midnight.footnote()) == "No feed logged since Jan 6 at 1:10 AM")
  }

  /// The screen still carries the last minute tick when a feed is saved after it.
  @Test func feedSavedBetweenTicksBringsBackANormalEstimateAtOnce() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    try await journal.append(bottle(feed))
    let tick = feed + 200 * 60
    var now = tick
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .disabled, clock: { now })
    await store.refresh()
    func shown() throws -> (result: FeedEstimate, stage: EstimateStage) {
      let shownNow = store.journalNow(tick: tick)
      let result = try #require(store.summary).nextFeedEstimate(
        preference: .automatic(fallbackMinutes: 180), now: shownNow, calendar: .current)
      return (result, result.stage(now: shownNow))
    }
    let before = try shown()
    #expect(before.result.estimate == .around(feed + 180 * 60))
    #expect(before.stage == .now)

    now = tick + 37
    #expect(await store.save(.bottle(amount: nil), at: now))
    let after = try shown()
    #expect(after.result.estimate == .around(now + 180 * 60))
    #expect(after.stage == .upcoming)
  }

  private func content(practice: Bool = false, running: Bool = false) -> CareWidgetContent {
    var events = [bottle(feed), CareEvent(date: feed + 90 * 60, kind: .diaper(.wet))]
    if running { events.append(CareEvent(date: feed + 95 * 60, kind: .nursingStart(side: .left))) }
    return .ready(
      WidgetSnapshot(
        summary: Summary(events: events), generatedAt: feed + 100 * 60, intervalMinutes: 180,
        practice: practice))
  }

  /// The words of the estimate on a Care times face, in English.
  @Test func lockFaceSpeaksOnlyThePassedEstimate() {
    func speech(_ content: CareWidgetContent, minutes: Double) -> String {
      CareWidgetLockScreen(content: content, now: feed + minutes * 60, width: 148).speech
    }
    let words = "Next feed estimate: around now."
    #expect(!speech(content(), minutes: 179).contains("estimate"))
    #expect(speech(content(), minutes: 180).hasSuffix(words))
    #expect(speech(content(), minutes: 3000).hasSuffix(words))
    #expect(!speech(content(practice: true), minutes: 300).contains("estimate"))
    #expect(!speech(content(running: true), minutes: 300).contains("estimate"))
  }

  @Test func smallSpeaksTheRingAndLargerFacesTheirFoot() throws {
    for (family, spoken) in [
      (WidgetFamily.systemSmall, "Two feeds. Next feed estimate: around now."),
      (.systemMedium, "Two feeds."), (.systemLarge, "Two feeds."),
    ] {
      let line = CareDayLine(
        now: feed, family: family, palette: .light, marks: [], running: nil, side: nil,
        estimate: .now, timesOnly: false, axisOnly: false, summary: "Two feeds.")
      #expect(line.speech == spoken)
    }
    let format = Date.FormatStyle(timeZone: .gmt).hour(.twoDigits(amPM: .omitted)).minute()
    let estimate = feed + 180 * 60
    let before = CareEstimateText.around(estimate, now: estimate - 1, format: format)
    #expect(before.hasPrefix("around 0"))
    #expect(CareEstimateText.around(estimate, now: estimate, format: format) == "around now")
  }

  @Test func nextFeedFaceSaysAroundNow() {
    let rows = NextFeedAccessoryFace(content: content(), now: feed + 180 * 60).rows
    #expect(rows.last?.glyph == .estimate)
    #expect(rows.last?.value == .words("around now"))
    #expect(rows.last?.speech == "Estimated feed around now")
    let practice = NextFeedAccessoryFace(content: content(practice: true), now: feed + 400 * 60)
    #expect(practice.rows.last?.value == .words("Practice"))
  }

  /// Entry dates from 12:50 PM: exact minutes to 1:50, then ten-minute steps to 3:50.
  @Test func timelineSwitchesInTheEstimatesOwnMinute() {
    func dates(estimate minutes: Double, running: Bool = false) -> [Double] {
      let start = feed + 100 * 60
      var events = [bottle(start + (minutes - 180) * 60)]
      if running { events.append(CareEvent(date: start, kind: .nursingStart(side: .left))) }
      let snapshot = WidgetSnapshot(
        summary: Summary(events: events), generatedAt: start, intervalMinutes: 180)
      return CareWidgetEntry(date: start, content: .ready(snapshot)).timeline.entries.map {
        $0.date.timeIntervalSince(start) / 60
      }
    }
    let plain = dates(estimate: 30)
    #expect(plain.count == 73)
    let extra = dates(estimate: 97.5)
    #expect(extra.count == 74)
    #expect(extra.contains(97))
    #expect(extra == extra.sorted())
    #expect(dates(estimate: 100) == plain)
    #expect(dates(estimate: 181) == plain)
    #expect(dates(estimate: 97, running: true) == plain)
  }
}
