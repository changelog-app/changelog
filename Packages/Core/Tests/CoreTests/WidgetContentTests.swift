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
      {"bottle_ml":90,"day_ms":1767571200000,"diaper":{"at_ms":1767612600000,"kind":"mixed"},\
      "dirty":1,"feed":{"at_ms":1767610800000,"kind":"bottle","ml":90},"feeds":2,"marks":[\
      {"at_ms":1767608400000,"kind":"nursing","side":"left"},\
      {"at_ms":1767610800000,"kind":"bottle"},{"at_ms":1767612600000,"kind":"diaper"}],\
      "since_ms":\(Int64(DayLineWindow(now: noon).start.timeIntervalSince1970 * 1000)),"wet":1}
      """
    #expect(try json(WidgetContent(events: shown, now: noon, calendar: utc)) == expected)
    #expect(try json(WidgetContent(events: shown + hidden, now: noon, calendar: utc)) == expected)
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
    #expect(app.runningFeedStart == nil && app.today?.feeds == 1)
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
    #expect(times.today == nil && times.lastFeed == nil)
    typealias Phone = PhoneWidgetState
    func shown(_ server: PracticeWidgetTimes, _ shared: UUID?, _ phone: Phone?) -> WidgetSnapshot {
      .showing(
        server: server, known: known, shared: shared, local: local, phone: phone, now: noon,
        calendar: utc)
    }
    let server = try reply(content)
    let unsent = own + [event(-10, .diaper(.dirty))]
    #expect(shown(server, own.revision, phone(own)).today?.feeds == 2)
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
        phone: phone(own), now: noon, calendar: utc)
    }
    #expect(try shown(local) == local)
    // Gone, and nothing new on the server: the content brings all of it back.
    let restored = try shown(nil)
    #expect(restored.lastFeed == local.lastFeed && restored.marks == local.marks)
    #expect(restored.today?.bottleTotal == 90 && restored.volumeUnit == .fluidOunces)
  }

  // MARK: Days

  @Test func oldSnapshotAndContentCrossMidnight() throws {
    // The reader's own file is 13 hours old, from the evening before.
    let evening = [event(-900, .bottle(amount: milliliters)), event(-790, .diaper(.wet))]
    let local = WidgetSnapshot(
      summary: Summary(events: evening), generatedAt: noon - 13 * 3600, preference: .fixed(180),
      calendar: utc)
    let known = WidgetSnapshot(
      serverFeed: noon - 900 * 60, serverDiaper: noon - 790 * 60, changedAt: noon - 13 * 3600)
    func shown(_ content: WidgetContent?, at now: Date) throws -> WidgetSnapshot {
      .showing(
        server: try reply(try json(content)), known: known, shared: evening.revision,
        local: local, phone: phone(evening, estimate: .fixed(180)), now: now, calendar: utc)
    }
    let events = evening + [event(-60, .bottle(amount: milliliters))]
    let content = WidgetContent(events: events, now: noon, calendar: utc)
    let today = try shown(content, at: noon)
    #expect(today.today(on: noon, calendar: utc)?.feeds == 1)
    #expect(today.today(on: noon, calendar: utc)?.wet == 0)
    #expect(today.nextFeedAround == noon + 7200)
    let opened = WidgetSnapshot(
      summary: Summary(events: events), generatedAt: noon, preference: .off, calendar: utc)
    #expect(today.visibleMarks(now: noon) == opened.visibleMarks(now: noon))

    // Published yesterday, drawn today: a new day starts at zero.
    let tomorrow = noon + 13 * 3600
    let next = try shown(content, at: tomorrow)
    #expect(next.today(on: tomorrow, calendar: utc)?.feeds == 0)
    // The publisher's clock is past midnight already. Nobody knows this phone's day then.
    let ahead = WidgetContent(events: events, now: tomorrow, calendar: utc)
    let early = try shown(ahead, at: noon)
    #expect(early.today(on: noon, calendar: utc) == nil)
    #expect(early.today(on: tomorrow, calendar: utc)?.feeds == 0)
    #expect(early.lastFeed != nil)
  }

  @Test func anotherTimeZoneHidesOnlyTotals() throws {
    let own = [event(-600, .diaper(.wet))]
    let theirs = own + [event(-60, .bottle(amount: milliliters))]
    let known = WidgetSnapshot(serverFeed: nil, serverDiaper: noon - 36000, changedAt: noon - 3600)
    let content = try json(WidgetContent(events: theirs, now: noon, calendar: zone(-8)))
    func shown(_ calendar: Calendar) throws -> WidgetSnapshot {
      .showing(
        server: try reply(content), known: known, shared: own.revision, local: nil,
        phone: phone(own), now: noon, calendar: calendar)
    }
    let abroad = try shown(zone(1))
    #expect(abroad.today == nil && !abroad.countsAreCurrent)
    #expect(abroad.lastFeed?.amount == 90 && abroad.lastDiaperKind == .wet)
    #expect(abroad.marks?.count == 2)
    #expect(try shown(zone(-8)).today?.feeds == 1)
  }

  /// Half an hour after midnight in New York, clocks already on summer time. Panama is an hour
  /// behind and still in yesterday, whose start was midnight for both.
  @Test func daylightSavingDoesNotTurnAnotherDayIntoZero() throws {
    func calendar(_ zone: String) throws -> Calendar {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = try #require(TimeZone(identifier: zone))
      return calendar
    }
    let now = try #require(ISO8601DateFormatter().date(from: "2027-03-15T04:30:00Z"))
    let feed = CareEvent(date: now - 600, kind: .bottle(amount: milliliters))
    let own: [CareEvent] = []
    let content = try json(
      WidgetContent(events: [feed], now: now, calendar: calendar("America/Panama")))
    let shown = WidgetSnapshot.showing(
      server: try reply(content), known: nil, shared: own.revision, local: nil, phone: phone(own),
      now: now, calendar: try calendar("America/New_York"))
    #expect(shown.today == nil && shown.lastFeed?.amount == 90)
  }

  @Test func timerRunningHereJoinsTheOthersEntries() throws {
    let own = [event(-700, .diaper(.wet)), event(-90, .nursingStart(side: .left))]
    let known = WidgetSnapshot(serverFeed: nil, serverDiaper: noon - 42000, changedAt: noon - 9000)
    func shown(_ theirs: [CareEvent], now: Date) throws -> WidgetSnapshot {
      let content = try json(
        WidgetContent(events: [own[0]] + theirs, now: noon, calendar: utc))
      return .showing(
        server: try reply(content), known: known, shared: own.revision, local: nil,
        phone: phone(own, estimate: .fixed(180)), now: now, calendar: utc)
    }
    let later = try shown([event(-60, .bottle(amount: milliliters))], now: noon)
    #expect(later.runningFeedStart == noon - 5400 && later.runningFeedSide == .left)
    #expect(later.lastFeed?.kind == .bottle && later.lastFeedStart == noon - 3600)
    #expect(later.nextFeedAround == nil && later.today?.feeds == 2)
    let earlier = try shown([event(-120, .bottle(amount: milliliters))], now: noon)
    #expect(earlier.lastFeed?.kind == .nursing && earlier.lastFeedStart == noon - 5400)
    // It began yesterday, so today doesn't count it. Nor does it count a start from a fast clock.
    #expect(try shown([], now: noon + 13 * 3600).today?.feeds == 0)
    let ahead = [own[0], event(24 * 60, .nursingStart(side: .left))]
    let early = WidgetSnapshot.showing(
      server: try reply(try json(WidgetContent(events: [own[0]], now: noon, calendar: utc))),
      known: known, shared: ahead.revision, local: nil, phone: phone(ahead), now: noon,
      calendar: utc)
    #expect(early.runningFeedStart == noon + 86400 && early.today?.feeds == 0)
  }
}
