import Foundation
import Testing

@testable import Core

struct WidgetSnapshotTests {
  private let midnight = Date(timeIntervalSince1970: 86_400)

  @Test func retainedPracticeHistoryDoesNotEnterAnotherEnrollmentsFallback() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      _ = try await journal.prepareSharing()
      let old = SyncScope(accountID: UUID(), logID: UUID())
      let current = SyncScope(accountID: UUID(), logID: UUID())
      let author = UUID()
      let previous = CareEvent(kind: .diaper(.wet), by: UUID())
      let pending = CareEvent(kind: .bottle(amount: nil), by: author)
      let remote = CareEvent(kind: .diaper(.dirty), by: UUID())
      func line(_ event: CareEvent) throws -> String {
        try #require(String(data: try Journal.line(for: event), encoding: .utf8))
      }
      try await journal.mergeScoped([line(previous)], scope: old)
      try await journal.mergeScoped([line(remote)], scope: current)
      _ = try await journal.appendPractice(pending, scope: current)
      let state = try await journal.scopedWidgetState(current, author: author)
      #expect(Set(state.events.map(\.id)) == [remote.id, pending.id])
      #expect(state.hasPendingUploads)
      #expect(try await journal.load().contains { $0.id == previous.id })
    }
  }

  @Test func completeServerSummaryReplacesEveryFallbackFieldUnlessPending() throws {
    let response = Data(
      #"{"last_feed_at_ms":null,"last_diaper_at_ms":75000,"nursing_since_ms":null,"updated_at_ms":80001}"#
        .utf8)
    let server = try JSONDecoder().decode(PracticeWidgetTimes.self, from: response)
    let local = WidgetSnapshot(
      practiceRunningFeedStart: midnight, lastFeedStart: midnight, lastDiaper: nil,
      generatedAt: midnight)
    let chosen = try #require(
      PracticeWidgetTimes.choose(server: server, fallback: local, hasPendingUploads: false))
    #expect(chosen.runningFeedStart == nil && chosen.lastFeedStart == nil)
    #expect(chosen.lastDiaper == Date(timeIntervalSince1970: 75))
    #expect(chosen.generatedAt == Date(timeIntervalSince1970: 80.001))
    #expect(chosen.practice == true)
    #expect(
      PracticeWidgetTimes.choose(server: server, fallback: local, hasPendingUploads: true) == local)
    #expect(
      PracticeWidgetTimes.choose(server: nil, fallback: local, hasPendingUploads: false) == local)
    let real = WidgetSnapshot(summary: Summary(events: []), generatedAt: midnight)
    #expect(
      PracticeWidgetTimes.choose(server: nil, fallback: real, hasPendingUploads: false) == nil)
  }

  @Test func partialResponseCannotEraseFallbackTimes() {
    let partial = Data(#"{"updated_at_ms":70000}"#.utf8)
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(PracticeWidgetTimes.self, from: partial)
    }
  }

  @Test func realServerSnapshotKeepsOnlyTimes() throws {
    let snapshot = WidgetSnapshot(
      practiceRunningFeedStart: midnight, lastFeedStart: midnight, lastDiaper: midnight,
      generatedAt: midnight, practice: false)
    let data = try JSONEncoder().encode(snapshot)
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(fields["practice"] as? Bool == false)
    #expect(
      Set(fields.keys) == [
        "practice", "runningFeedStart", "lastFeedStart", "lastDiaper", "generatedAt",
      ])
  }

  @Test func realRemoteTimesKeepOnlyMatchingLocalDetails() {
    let local = WidgetSnapshot(
      summary: Summary(events: [
        CareEvent(date: midnight, kind: .diaper(.mixed)),
        CareEvent(date: midnight, kind: .pumpStart),
        CareEvent(date: midnight, kind: .nursingStart(side: .left)),
      ]), generatedAt: midnight)
    let remote = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: midnight + 60, lastDiaper: midnight,
      generatedAt: midnight + 60)
    let combined = WidgetSnapshot(realTimes: remote, local: local)
    #expect(combined.lastDiaperKind == .mixed && combined.runningPumpStart == midnight)
    #expect(combined.runningFeedStart == nil && combined.runningFeedSide == nil)
    #expect(combined.lastFeedStart == midnight + 60 && combined.lastFeed == nil)
    #expect(combined.today == nil && combined.recent == nil && combined.marks == nil)
    #expect(WidgetSnapshot(realTimes: remote, local: nil).lastDiaperKind == nil)
  }

  @Test(arguments: [false, true])
  func noCareTimesWithoutEntries(includeOrphanStop: Bool) {
    let stop = CareEvent(date: midnight, kind: .nursingStop(startID: UUID()))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: includeOrphanStop ? [stop] : []), generatedAt: midnight)
    #expect(snapshot.runningFeedStart == nil)
    #expect(snapshot.lastFeedStart == nil)
    #expect(snapshot.lastDiaper == nil)
    #expect(snapshot.generatedAt == midnight)
  }

  @Test func runningFeedAndDiaperSurviveMidnight() {
    let diaper = CareEvent(date: midnight.addingTimeInterval(-3600), kind: .diaper(.mixed))
    let nursing = CareEvent(date: midnight.addingTimeInterval(-600), kind: .nursingStart(side: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [diaper, nursing]), generatedAt: midnight)
    #expect(snapshot.runningFeedStart == nursing.date)
    #expect(snapshot.lastFeedStart == nursing.date)
    #expect(snapshot.lastDiaper == diaper.date)
  }

  @Test func membershipPracticeEncodesOnlyTimesAndPracticeLabel() throws {
    let snapshot = WidgetSnapshot(
      practiceRunningFeedStart: midnight, lastFeedStart: midnight, lastDiaper: midnight,
      generatedAt: midnight)
    let data = try JSONEncoder().encode(snapshot)
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(
      Set(fields.keys) == [
        "runningFeedStart", "lastFeedStart", "lastDiaper", "generatedAt", "practice",
      ])
    #expect(fields["practice"] as? Bool == true)
    #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: data) == snapshot)
  }

  @Test func practiceNeverPublishesMarksOrPumpDetails() throws {
    let summary = Summary(events: [
      CareEvent(date: midnight, kind: .diaper(.mixed)),
      CareEvent(date: midnight, kind: .pumpStart),
      CareEvent(date: midnight, kind: .nursingStart(side: .left)),
    ])
    let practice = WidgetSnapshot(practiceSummary: summary, generatedAt: midnight)
    #expect(practice.marks == nil && practice.lastDiaperKind == nil)
    #expect(practice.runningPumpStart == nil && practice.visibleMarks(now: midnight).isEmpty)
    #expect(WidgetSnapshot(summary: summary, generatedAt: midnight, practice: true) == practice)
    let old = Data(
      """
      {"generatedAt":0,"practice":true,"lastDiaperKind":"mixed","runningPumpStart":0,
       "recent":[{"date":0,"kind":"diaper"}],"marks":[{"date":0,"kind":"diaper"}]}
      """.utf8)
    let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: old)
    #expect(decoded.visibleMarks(now: decoded.generatedAt).isEmpty)
    #expect(decoded.runningPumpStart == nil && decoded.lastDiaperKind == nil)
  }

  @Test(arguments: [false, true])
  func stoppedFeedUsesLatestStartNotStop(bottleIsLater: Bool) {
    let nursing = CareEvent(date: midnight, kind: .nursingStart(side: .left))
    let bottle = CareEvent(
      date: midnight.addingTimeInterval(bottleIsLater ? 300 : -300), kind: .bottle(amount: nil))
    let stop = CareEvent(
      date: midnight.addingTimeInterval(600), kind: .nursingStop(startID: nursing.id))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [nursing, bottle, stop]), generatedAt: stop.date, intervalMinutes: 90
    )
    #expect(snapshot.runningFeedStart == nil)
    #expect(snapshot.lastFeedStart == (bottleIsLater ? bottle.date : nursing.date))
    #expect(snapshot.lastFeed?.date == snapshot.lastFeedStart)
    #expect(snapshot.lastFeed?.kind == (bottleIsLater ? .bottle : .nursing))
    #expect(snapshot.lastFeed?.side == (bottleIsLater ? nil : .left))
    #expect(snapshot.nextFeedAround == snapshot.lastFeedStart?.addingTimeInterval(5400))
  }

  @Test func encodedSnapshotContainsOnlyAllowedDetails() throws {
    let nursing = CareEvent(date: midnight, kind: .nursingStart(side: .right))
    let bottle = CareEvent(
      date: midnight.addingTimeInterval(60),
      kind: .bottle(amount: .init(value: 20, unit: .milliliters), milk: .formula))
    let diaper = CareEvent(date: midnight.addingTimeInterval(120), kind: .diaper(.wet))
    let generatedAt = midnight.addingTimeInterval(180)
    let note = CareEvent(date: generatedAt, kind: .note("Synthetic checkup"))
    let growth = CareEvent(
      date: generatedAt, kind: .growth(.init(length: .init(value: 52, unit: .centimeters))))
    let edit = CareEvent(
      kind: .correction(entryID: note.id, replacement: .note(date: note.date, text: "Revised note"))
    )
    let pump = CareEvent(
      date: generatedAt, kind: .pump(amount: .init(value: 75, unit: .milliliters), duration: 60))
    let pumping = CareEvent(date: generatedAt, kind: .pumpStart)
    let summary = Summary(events: [nursing, bottle, diaper, pump, pumping, note, growth, edit])
    let snapshot = WidgetSnapshot(
      summary: summary, generatedAt: generatedAt, intervalMinutes: 90, volumeUnit: .fluidOunces)
    let data = try JSONEncoder().encode(snapshot)
    let decoder = JSONDecoder()
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(
      Set(fields.keys) == [
        "runningFeedStart", "lastFeedStart", "lastDiaper", "generatedAt", "runningFeedSide",
        "lastFeed", "today", "recent", "volumeUnit", "practice",
        "marks", "runningPumpStart", "lastDiaperKind",
      ])
    let lastFeed = try #require(fields["lastFeed"] as? [String: Any])
    #expect(Set(lastFeed.keys) == ["date", "kind", "amount"])
    let today = try #require(fields["today"] as? [String: Any])
    #expect(Set(today.keys) == ["day", "feeds", "bottleTotal", "wet", "dirty"])
    let recent = try #require(fields["recent"] as? [[String: Any]])
    #expect(recent.allSatisfy { Set($0.keys) == ["date", "kind"] })
    let marks = try #require(fields["marks"] as? [[String: Any]])
    #expect(marks.allSatisfy { Set($0.keys) == ["date", "kind"] })
    #expect(snapshot.marks?.map(\.kind) == [.bottle, .diaper])
    #expect(snapshot.runningPumpStart == pumping.date)
    #expect(snapshot.lastDiaperKind == .wet)
    #expect(snapshot.recent?.map(\.kind) == [.diaper, .bottle, .nursing])
    #expect(snapshot.runningFeedSide == .right)
    #expect(snapshot.lastFeed?.amount == 20)
    #expect(snapshot.nextFeedAround == nil)
    #expect(snapshot.volumeUnit == .fluidOunces)
    #expect(snapshot.practice == false)
    #expect(try decoder.decode(WidgetSnapshot.self, from: data) == snapshot)
  }

  @Test func decodesDatesOnlySnapshot() throws {
    let data = Data(
      #"{"runningFeedStart":10,"lastFeedStart":20,"lastDiaper":30,"generatedAt":40}"#.utf8)
    let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    #expect(snapshot.runningFeedStart == Date(timeIntervalSinceReferenceDate: 10))
    #expect(snapshot.lastFeedStart == Date(timeIntervalSinceReferenceDate: 20))
    #expect(snapshot.lastDiaper == Date(timeIntervalSinceReferenceDate: 30))
    #expect(snapshot.generatedAt == Date(timeIntervalSinceReferenceDate: 40))
    #expect(snapshot.runningFeedSide == nil && snapshot.nextFeedAround == nil)
    #expect(snapshot.lastFeed == nil && snapshot.recent == nil)
    #expect(snapshot.today(on: snapshot.generatedAt) == nil)
    #expect(snapshot.volumeUnit == nil && snapshot.practice == nil)
    #expect(snapshot.marks == nil && snapshot.lastDiaperKind == nil)
    #expect(snapshot.runningPumpStart == nil)
  }
}

extension WidgetSnapshotTests {
  @Test func marksUseClosedStartWindowAndAgeOffWithoutSaving() throws {
    let start = midnight - 43_200
    let nursing = CareEvent(date: start, kind: .nursingStart(side: .left))
    let summary = Summary(events: [
      CareEvent(date: start - 1, kind: .diaper(.dirty)),
      nursing, CareEvent(date: start + 60, kind: .nursingStop(startID: nursing.id)),
      CareEvent(date: midnight, kind: .diaper(.mixed)),
      CareEvent(date: midnight + 1, kind: .bottle(amount: nil)),
    ])
    let snapshot = WidgetSnapshot(summary: summary, generatedAt: midnight)
    #expect(snapshot.marks?.map(\.date) == [start, midnight])
    #expect(snapshot.marks?.first?.side == .left)
    #expect(snapshot.lastDiaperKind == .mixed)
    #expect(snapshot.visibleMarks(now: midnight + 60).map(\.date) == [midnight])
    let data = try JSONEncoder().encode(snapshot)
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let marks = try #require(fields["marks"] as? [[String: Any]])
    #expect(Set(marks[0].keys) == ["date", "kind", "side"])
  }

  @Test func onlyNewest48MarksSurviveCreationAndDecoding() throws {
    let events = (1...50).map {
      CareEvent(date: Date(timeIntervalSinceReferenceDate: Double($0)), kind: .diaper(.wet))
    }
    let now = try #require(events.last?.date)
    let full = WidgetSnapshot(summary: Summary(events: events), generatedAt: now)
    #expect(full.marks?.map(\.date) == events.suffix(48).map(\.date))
    let rows = (1...50).map { #"{"date":\#($0),"kind":"diaper"}"# }.joined(separator: ",")
    let data = Data(#"{"generatedAt":50,"marks":[\#(rows)]}"#.utf8)
    #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: data).marks == full.marks)
  }

  @Test func fallbackFiltersRecentAndNeverReplacesEmptyMarks() throws {
    func decode(_ extra: String) throws -> WidgetSnapshot {
      let data = Data(
        """
        {"generatedAt":0,"runningFeedStart":-30,\(extra)"recent":[
          {"date":1,"kind":"bottle"},{"date":-30,"kind":"nursing"},
          {"date":-60,"kind":"diaper"},{"date":-120,"kind":"nursing"},
          {"date":-43201,"kind":"diaper"}]}
        """.utf8)
      return try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
    let now = Date(timeIntervalSinceReferenceDate: 0)
    let marks = try decode("").visibleMarks(now: now)
    #expect(marks.map(\.kind) == [.nursing, .diaper])
    #expect(marks.first?.side == nil)
    #expect(try decode(#""marks":[],"#).visibleMarks(now: now).isEmpty)
  }

  @Test func latestFiveAndLocalDayTotalsUseVisibleEntries() throws {
    let day = Calendar.current.startOfDay(for: midnight)
    let prior = CareEvent(date: day - 1, kind: .nursingStart(side: .left))
    let wet = CareEvent(date: day, kind: .diaper(.wet))
    let dirty = CareEvent(date: day + 1, kind: .diaper(.dirty))
    let mixed = CareEvent(date: day + 2, kind: .diaper(.mixed))
    let unknown = CareEvent(date: day + 3, kind: .bottle(amount: nil))
    let bottle = CareEvent(
      date: day + 4, kind: .bottle(amount: .init(value: 2, unit: .fluidOunces)))
    let removed = CareEvent(
      date: day + 5, kind: .bottle(amount: .init(value: 90, unit: .milliliters)))
    let removal = CareEvent(
      date: day + 6, kind: .correction(entryID: removed.id, replacement: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [prior, wet, dirty, mixed, unknown, bottle, removed, removal]),
      generatedAt: day + 7)
    let today = try #require(snapshot.today(on: day + 8))
    #expect(today.day == day && today.feeds == 2 && today.wet == 2 && today.dirty == 2)
    #expect(abs(today.bottleTotal - 59.147059125) < 0.000_001)
    #expect(snapshot.lastFeed?.amount == today.bottleTotal)
    #expect(snapshot.recent?.map(\.date) == [bottle, unknown, mixed, dirty, wet].map(\.date))
    let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))
    let stale = try #require(snapshot.today(on: nextDay))
    #expect(stale.day == nextDay && stale.feeds == 0 && stale.bottleTotal == 0)
    #expect(stale.wet == 0 && stale.dirty == 0)
  }

  @Test func decodedRecentListIsBounded() throws {
    let rows = (1...6).map { #"{"date":\#($0),"kind":"diaper"}"# }.joined(separator: ",")
    let data = Data(#"{"generatedAt":0,"recent":[\#(rows)]}"#.utf8)
    let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    #expect(snapshot.recent?.count == 5)
  }

  @Test func oldStoredDayShowsZeroTotalsRegardlessOfGenerationTime() throws {
    let data = Data(
      #"{"generatedAt":176400,"today":{"day":0,"feeds":2,"wet":1,"dirty":1,"bottleTotal":30}}"#.utf8
    )
    let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let totals = try #require(snapshot.today(on: snapshot.generatedAt, calendar: calendar))
    #expect(totals.day == calendar.startOfDay(for: snapshot.generatedAt))
    #expect(totals.feeds == 0 && totals.bottleTotal == 0 && totals.wet == 0 && totals.dirty == 0)
  }

  @Test func changedTimeZoneDoesNotReportFalseZeroTotals() throws {
    let data = Data(
      #"{"generatedAt":43200,"today":{"day":0,"feeds":2,"wet":0,"dirty":0,"bottleTotal":30}}"#.utf8)
    let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3600))
    #expect(snapshot.today(on: snapshot.generatedAt, calendar: calendar) == nil)
  }
}
