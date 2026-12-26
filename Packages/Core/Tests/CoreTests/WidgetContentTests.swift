import Foundation
import Testing

@testable import Core

/// What one phone publishes for the others' widgets, and what theirs make of it.
struct WidgetContentTests {
  private let noon = Date(timeIntervalSince1970: 1_767_614_400)
  private let milliliters = Volume(value: 90, unit: .milliliters)

  private var utc: Calendar { zone(0) }

  private func zone(_ hours: Int) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: hours * 3600) ?? .gmt
    return calendar
  }

  private func event(_ minutes: Double, _ kind: CareEvent.Kind) -> CareEvent {
    CareEvent(date: noon + minutes * 60, kind: kind)
  }

  private func session(_ minutes: Double, lasting: Double, _ side: Side) -> [CareEvent] {
    let start = event(minutes, .nursingStart(side: side))
    return [start, event(minutes + lasting, .nursingStop(startID: start.id))]
  }

  private func phone(
    _ events: [CareEvent], estimate: EstimatePreference = .off
  ) -> PhoneWidgetState {
    PhoneWidgetState(
      summary: Summary(events: events), revision: events.revision, estimate: estimate,
      volumeUnit: .fluidOunces)
  }

  private func reply(_ content: String?, changed: Double = 0) throws -> PracticeWidgetTimes {
    let feed = Int64((noon.timeIntervalSince1970 - 3600) * 1000)
    let updated = Int64((noon.timeIntervalSince1970 + changed * 60) * 1000)
    let json = """
      {"last_feed_at_ms":\(feed),"last_diaper_at_ms":null,"nursing_since_ms":null,\
      "updated_at_ms":\(updated)\(content.map { ",\"content\":\($0)" } ?? "")}
      """
    return try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(json.utf8))
  }

  private func json(_ content: WidgetContent?) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(try #require(content))
    return try #require(String(bytes: data, encoding: .utf8))
  }

  /// The server drops every other field, and all content if one of these is missing.
  @Test func sendsWhatTheServerAcceptsAndNothingPrivate() throws {
    let shown =
      session(-100, lasting: 20, .left)
      + [
        event(-60, .bottle(amount: milliliters, milk: .formula)), event(-30, .diaper(.mixed)),
      ]
    let start = event(-10, .nursingStart(side: .right))
    let hidden = [
      start, event(-9, .nursingSwitch(startID: start.id, side: .left)), event(-8, .pumpStart),
      event(-7, .note("A synthetic note")), event(-6, .pump(amount: milliliters, duration: 60)),
      event(-5, .growth(GrowthMeasurement(weight: Weight(value: 9, unit: .pounds)))),
    ]
    let expected = """
      {"bottle_ml":90,"complete":true,"day_ms":1767571200000,"diaper":{"at_ms":1767612600000,"kind":"mixed"},\
      "dirty":1,"feed":{"at_ms":1767610800000,"kind":"bottle","ml":90},"feeds":2,"marks":[\
      {"at_ms":1767608400000,"kind":"nursing","side":"left"},\
      {"at_ms":1767610800000,"kind":"bottle","ml":90},\
      {"at_ms":1767612600000,"diaper":"mixed","kind":"diaper"}],\
      "since_ms":\(Int64(DayLineWindow(now: noon).start.timeIntervalSince1970 * 1000)),"wet":1}
      """
    #expect(try json(WidgetContent(events: shown, now: noon, calendar: utc)) == expected)
    #expect(try json(WidgetContent(events: shown + hidden, now: noon, calendar: utc)) == expected)
    // Builds through 2836 still get their day's totals. Here that day is six hours old.
    let early = event(-420, .bottle(amount: nil))
    let content = WidgetContent(events: shown + [early], now: noon, calendar: zone(-6))
    #expect(content?.feeds == 2 && content?.bottleMilliliters == 90)
    #expect(content?.marks.map(\.milliliters) == [0, nil, 90, nil])
  }

  /// Its correction is stamped 30 hours ahead. The app applies it, so the session counts.
  @Test func sessionEndedByAFastClockCounts() throws {
    let start = event(-60, .nursingStart(side: .left))
    let ahead = Int64((noon.timeIntervalSince1970 + 30 * 3600) * 1000)
    let edit = CareEvent(
      date: noon,
      kind: .correction(
        entryID: start.id, replacement: .nursing(start: start.date, end: noon - 1800, side: .left)),
      hlc: .init(wall: ahead, counter: 0))
    let app = WidgetSnapshot(
      summary: Summary(events: [start, edit]), generatedAt: noon, preference: .off, calendar: utc)
    #expect(app.runningFeedStart == nil && app.totals(now: noon)?.feeds == 1)
    #expect(WidgetContent(events: [start, edit], now: noon, calendar: utc)?.feeds == 1)
  }

  /// One number stands for every reader's own setting.
  @Test(arguments: [1, 6, 11, 16], [false, true])
  func learnedEstimateHoldsForEveryFallback(count: Int, topUp: Bool) {
    for gap in [100.0, 180, 290] {
      // Long nights: a setting can accept them only with enough daytime feeds.
      var events = (0..<count).map { index in
        event(-Double(index) * gap - (index % 4 == 3 ? 60 : 0) - 30, .bottle(amount: nil))
      }
      // Within the last feed's half hour. Until something is learned, the app counts from it.
      if topUp { events.append(event(-10, .bottle(amount: nil))) }
      let summary = Summary(events: events)
      let learned = summary.learnedEstimate(now: noon, calendar: utc)
      for minutes in stride(from: 5, through: 600, by: 5) {
        let own = summary.nextFeedEstimate(
          preference: .automatic(fallbackMinutes: minutes), now: noon, calendar: utc)
        let last = noon + (Double(minutes) - (topUp ? 10 : 30)) * 60
        let date = learned.flatMap { minutes >= $0.fromMinutes ? $0.date : nil } ?? last
        #expect(own.estimate == .around(date), "\(gap) \(minutes)")
      }
      #expect((learned != nil) == (count >= FeedEstimate.minimumFeedCount))
    }
  }

  @Test func revisionNamesTheEntriesInAnyOrder() {
    let events = [event(-3, .diaper(.wet)), event(-2, .pumpStart), event(-1, .bottle(amount: nil))]
    #expect(events.revision == Array(events.reversed()).revision)
    let removal = event(0, .correction(entryID: events[0].id, replacement: nil))
    #expect(events.revision != (events + [removal]).revision)
    #expect(events.revision != Array(events.dropLast()).revision)
    let year = (0..<5000).map { event(-Double($0), .diaper(.wet)) }
    #expect(year.revision != (year + [removal]).revision)
  }

  @Test func phoneRecordSurvivesItsFile() throws {
    let events = [event(-10, .nursingStart(side: .left)), event(-5, .pumpStart)]
    for estimate in [EstimatePreference.off, .fixed(90), .automatic(fallbackMinutes: 200)] {
      let record = phone(events, estimate: estimate)
      let data = try JSONEncoder().encode(record)
      #expect(try JSONDecoder().decode(PhoneWidgetState.self, from: data) == record)
    }
  }

  // MARK: When another phone's content counts

  /// Before the content existed, or while something here waits: times only, as before.
  @Test(arguments: [false, true])
  func withoutProofTheTimesDecide(missing: Bool) throws {
    let own = [event(-120, .bottle(amount: milliliters)), event(-90, .diaper(.wet))]
    let theirs = own + [event(-60, .bottle(amount: milliliters))]
    let content = try json(WidgetContent(events: theirs, now: noon, calendar: utc))
    let local = missing ? nil : WidgetSnapshot(summary: Summary(events: own), generatedAt: noon)
    let known = WidgetSnapshot(
      serverFeed: noon - 7200, serverDiaper: noon - 5400, changedAt: noon - 5400)
    let times = WidgetSnapshot.merging(
      remote: try reply(nil).snapshot, known: known, local: local, automaticEstimate: false)
    #expect(times.totals(now: noon) == nil && times.lastFeed == nil)
    typealias Phone = PhoneWidgetState
    func shown(_ server: PracticeWidgetTimes, _ shared: UUID?, _ phone: Phone?) -> WidgetSnapshot {
      .showing(
        server: server, known: known, shared: shared, local: local, phone: phone)
    }
    let server = try reply(content)
    let unsent = own + [event(-10, .diaper(.dirty))]
    #expect(shown(server, own.revision, phone(own)).totals(now: noon)?.feeds == 2)
    #expect(shown(server, own.revision, phone(unsent)) == times)
    #expect(shown(server, nil, phone(own)) == times)
    #expect(shown(server, own.revision, nil) == times)
    #expect(shown(try reply(nil), own.revision, phone(own)) == times)
    for damaged in ["{\"feeds\":\"2\"}", "[]", "null", "7"] {
      #expect(shown(try reply(damaged), own.revision, phone(own)) == times)
    }
    // A record without a revision must not match a phone that never caught up.
    let unknown = PhoneWidgetState(
      summary: Summary(events: own), revision: nil, estimate: .off, volumeUnit: .fluidOunces)
    #expect(shown(server, nil, unknown) == times)
  }

  @Test func ownSnapshotStandsUntilTheLogChanges() throws {
    let own = [event(-60, .bottle(amount: milliliters))]
    let local = WidgetSnapshot(summary: Summary(events: own), generatedAt: noon)
    let content = try json(WidgetContent(events: own, now: noon, calendar: utc))
    let known = WidgetSnapshot(serverFeed: noon - 3600, serverDiaper: nil, changedAt: noon)
    func shown(_ local: WidgetSnapshot?) throws -> WidgetSnapshot {
      .showing(
        server: try reply(content), known: known, shared: own.revision, local: local,
        phone: phone(own))
    }
    #expect(try shown(local) == local)
    // Gone, and nothing new on the server: the content brings all of it back.
    let restored = try shown(nil)
    #expect(restored.lastFeed == local.lastFeed && restored.marks == local.marks)
    #expect(restored.totals(now: noon)?.bottleTotal == 90 && restored.volumeUnit == .fluidOunces)
  }

  // MARK: Totals

  /// The app stays closed for hours. Each time the line and its totals are what the app would show.
  @Test func totalsFollowTheLineWithTheAppClosed() throws {
    let evening = [event(-900, .bottle(amount: milliliters)), event(-715, .diaper(.mixed))]
    let events = evening + [event(-660, .bottle(amount: nil)), event(-60, .diaper(.wet))]
    func shown(by publisher: Date) throws -> WidgetSnapshot {
      let content = try json(WidgetContent(events: events, now: publisher, calendar: utc))
      return .showing(
        server: try reply(content), known: nil, shared: evening.revision, local: nil,
        phone: phone(evening))
    }
    let widget = try shown(by: noon)
    let opened = WidgetSnapshot(summary: Summary(events: events), generatedAt: noon)
    for (minutes, feeds, wet) in [(0.0, 1, 2), (4, 1, 2), (6, 1, 1), (61, 0, 1), (661, 0, 0)] {
      let now = noon + minutes * 60
      let totals = try #require(widget.totals(now: now))
      #expect(totals.feeds == feeds && totals.wet == wet && totals.bottleTotal == 0)
      #expect(totals == opened.totals(now: now))
      #expect(widget.visibleMarks(now: now) == opened.visibleMarks(now: now))
    }
    // The publisher's clock is ten minutes ahead: what it left out may still be on this line.
    let ahead = try shown(by: noon + 600)
    #expect(ahead.totals(now: noon) == nil && ahead.totals(now: noon + 600)?.feeds == 1)
  }

  /// New York skipped two o'clock half an hour ago: its clocks went on 13 hours since the line began,
  /// and Panama's 12. The line is twelve real hours for all of them.
  @Test(arguments: ["America/New_York", "America/Panama", "Asia/Tokyo"])
  func publishersDayAndTimeZoneChangeNothing(zone: String) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let now = try #require(ISO8601DateFormatter().date(from: "2027-03-14T07:30:00Z"))
    let events = [-43_200.0, -36_000, -600].map {
      CareEvent(date: now + $0, kind: .bottle(amount: milliliters))
    }
    let own: [CareEvent] = []
    let content = try json(WidgetContent(events: events, now: now, calendar: calendar))
    let shown = WidgetSnapshot.showing(
      server: try reply(content), known: nil, shared: own.revision, local: nil, phone: phone(own))
    let totals = [0, 60, 7200, 7260].map { shown.totals(now: now + $0)?.bottleTotal }
    #expect(totals == [270, 180, 180, 90])
  }

  /// Builds through 2836 don't say what a mark adds, or that they left one out.
  @Test func olderPublisherLeavesOnlyTheTotalsOut() throws {
    let bottle = event(-60, .bottle(amount: milliliters))
    let own: [CareEvent] = []
    let content = try json(WidgetContent(events: [bottle], now: noon, calendar: utc))
    for (field, less) in [
      ("\"kind\":\"bottle\",\"ml\":90}],", "\"kind\":\"bottle\"}],"), ("\"complete\":true,", ""),
      ("\"complete\":true,", "\"complete\":false,"),
    ] {
      let old = content.replacingOccurrences(of: field, with: less)
      #expect(old != content)
      let shown = WidgetSnapshot.showing(
        server: try reply(old), known: nil, shared: own.revision, local: nil, phone: phone(own))
      #expect(shown.totals(now: noon) == nil && shown.countsAreCurrent)
      #expect(shown.lastFeed?.amount == 90 && shown.marks?.count == 1)
    }
  }

  /// The published start is never earlier than the marks go back.
  @Test(arguments: [0.0004, 0.0006])
  func partOfAMillisecondHidesNoEntry(part: Double) throws {
    let now = noon + part
    let content = try #require(WidgetContent(events: [], now: now, calendar: utc))
    let start = DayLineWindow(now: now).start.timeIntervalSince1970
    #expect((0..<0.0011).contains(Double(content.since) / 1000 - start))
  }

  @Test func timerRunningHereJoinsTheOthersEntries() throws {
    let own = [event(-700, .diaper(.wet)), event(-90, .nursingStart(side: .left))]
    let known = WidgetSnapshot(serverFeed: nil, serverDiaper: noon - 42000, changedAt: noon - 9000)
    func shown(_ theirs: [CareEvent]) throws -> WidgetSnapshot {
      let content = try json(
        WidgetContent(events: [own[0]] + theirs, now: noon, calendar: utc))
      return .showing(
        server: try reply(content), known: known, shared: own.revision, local: nil,
        phone: phone(own, estimate: .fixed(180)))
    }
    let later = try shown([event(-60, .bottle(amount: milliliters))])
    #expect(later.runningFeedStart == noon - 5400 && later.runningFeedSide == .left)
    #expect(later.lastFeed?.kind == .bottle && later.lastFeedStart == noon - 3600)
    #expect(later.nextFeedAround == nil && later.totals(now: noon)?.feeds == 2)
    let earlier = try shown([event(-120, .bottle(amount: milliliters))])
    #expect(earlier.lastFeed?.kind == .nursing && earlier.lastFeedStart == noon - 5400)
    #expect(earlier.totals(now: noon)?.feeds == 2)
    // It began before the line does. Nor does a start from a fast clock count.
    #expect(try shown([]).totals(now: noon + 11 * 3600)?.feeds == 0)
    let ahead = [own[0], event(24 * 60, .nursingStart(side: .left))]
    let early = WidgetSnapshot.showing(
      server: try reply(try json(WidgetContent(events: [own[0]], now: noon, calendar: utc))),
      known: known, shared: ahead.revision, local: nil, phone: phone(ahead))
    #expect(early.runningFeedStart == noon + 86400 && early.totals(now: noon)?.feeds == 0)
  }
}
