import Foundation
import Testing

@testable import Core

private func time(_ seconds: Int) -> Date {
  Date(timeIntervalSinceReferenceDate: Double(seconds))
}

private func correct(_ original: CareEvent, _ replacement: Entry?) -> CareEvent {
  CareEvent(kind: .correction(entryID: original.id, replacement: replacement))
}

@Test func projectionUsesEffectiveDatesAndOriginalIDs() {
  let start = CareEvent(date: time(0), kind: .nursingStart(side: nil))
  let bottle = CareEvent(date: time(60), kind: .bottle(amount: nil))
  let diaper = CareEvent(date: time(120), kind: .diaper(.wet))
  let second = CareEvent(date: time(180), kind: .bottle(amount: nil))
  let amount = Volume(value: 2, unit: .fluidOunces)
  let events = [
    start, bottle, diaper, second, correct(bottle, .bottle(date: time(240), amount: amount)),
    correct(diaper, .diaper(date: time(120), kind: .dirty)),
  ]
  #expect(
    Timeline(events: events).entries.map(\.id) == [start.id, bottle.id, second.id, diaper.id])
  let summary = Summary(events: events)
  #expect(
    summary.lastBottle == CareEvent(id: bottle.id, date: time(240), kind: .bottle(amount: amount)))
  #expect(summary.lastDiaper?.kind == .diaper(.dirty))
  #expect(Summary(events: events + [correct(bottle, nil)]).lastBottle == second)
}

@Test func timeEditsKeepSwitchesAndSideEditsReplaceThem() {
  let start = CareEvent(date: time(0), kind: .nursingStart(side: .left))
  let change = CareEvent(date: time(60), kind: .nursingSwitch(startID: start.id, side: .right))
  let finished = Entry.nursing(start: time(10), end: time(120), side: .right)
  var events = [start, change, correct(start, finished)]
  let edited = Summary(events: events)
  #expect(edited.openNursing == nil)
  #expect(edited.lastNursing?.kind == .nursingStart(side: .left))
  #expect(edited.lastNursing?.date == time(10))
  #expect(edited.lastNursingEnd == time(120))
  #expect(edited.lastNursingSide == .right)
  events.append(correct(start, nil))
  #expect(Timeline(events: events).entries.isEmpty)
  events.append(correct(start, finished))
  #expect(Timeline(events: events).nursingSwitches(for: start.id) == [change])
  events.append(correct(start, .nursing(start: time(10), end: time(120), side: .both)))
  #expect(Timeline(events: events).nursingSwitches(for: start.id).isEmpty)
  #expect(Summary(events: events).lastNursing?.kind == .nursingStart(side: .both))
  #expect(Summary(events: events).lastNursingSide == .both)
}

@Test func latestFinishedFeedUsesEndEvenWhenAnInstantFeedStartsLater() {
  let long = CareEvent(date: time(0), kind: .nursingStart(side: .left))
  let instant = CareEvent(date: time(120), kind: .nursingStart(side: .right))
  let history = [
    long, CareEvent(date: time(60), kind: .nursingStop(startID: long.id)),
    instant, CareEvent(date: time(120), kind: .nursingStop(startID: instant.id)),
    correct(long, .nursing(start: time(0), end: time(180), side: .left)),
  ]
  let summary = Summary(events: history)
  #expect(summary.lastNursing == long)
  #expect(summary.lastNursingSide == .left)
  #expect(summary.lastNursingEnd == time(180))
  #expect(WidgetSnapshot(summary: summary, generatedAt: time(180)).lastFeedStart == instant.date)
}

@Test func validationUsesExactTimesAndHalfOpenIntervals() {
  let target = CareEvent(date: time(0), kind: .bottle(amount: nil))
  let feed = CareEvent(date: time(120), kind: .nursingStart(side: nil))
  let stop = CareEvent(date: time(240), kind: .nursingStop(startID: feed.id))
  let events = [target, feed, stop]
  func validate(_ replacement: Entry, _ history: [CareEvent]? = nil) -> CorrectionError? {
    CorrectionValidator.validate(
      entryID: target.id, replacement: replacement, events: history ?? events, now: time(305))
  }
  func feedEntry(_ start: Int, _ end: Int?) -> Entry {
    .nursing(start: time(start), end: end.map(time), side: nil)
  }
  #expect(validate(.diaper(date: time(300), kind: .wet)) == nil)
  #expect(validate(.diaper(date: time(306), kind: .wet)) == .inFuture)
  #expect(validate(.bottle(date: time(360), amount: nil)) == .inFuture)
  #expect(validate(feedEntry(306, nil)) == .inFuture)
  #expect(validate(feedEntry(300, 306)) == .inFuture)
  #expect(validate(feedEntry(119, 118)) == .endBeforeStart)
  #expect(validate(feedEntry(60, 120)) == nil)
  #expect(validate(feedEntry(60, 121)) == .overlapsNursing)
  #expect(validate(feedEntry(180, 180)) == nil)
  #expect(validate(feedEntry(240, nil)) == nil)
  #expect(validate(feedEntry(60, nil)) == .overlapsNursing)
  #expect(validate(feedEntry(300, 305), [target, feed]) == .overlapsNursing)
  #expect(validate(feedEntry(120, nil), events + [correct(feed, nil)]) == nil)
}

@Test func sectionsUseLocalDayAndBoundaryHours() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.locale = Locale(identifier: "en_US_POSIX")
  calendar.timeZone = try #require(TimeZone(secondsFromGMT: -8 * 3_600))
  let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14)))
  let minutes = [1439, 1020, 1019, 720, 719, 300, 299, 0, -1, -7 * 1440 - 1]
  let entries = minutes.map { minute in
    TimelineEntry(
      id: UUID(), value: .diaper(date: monday.addingTimeInterval(Double(minute * 60)), kind: .wet))
  }
  let sections = TimelineSections.group(entries, now: monday, calendar: calendar)
  #expect(
    sections.map(\.title) == [
      "EVENING", "AFTERNOON", "MORNING", "AFTER MIDNIGHT", "SUNDAY EVENING", "SUNDAY EVENING",
    ])
  #expect(Set(sections.map(\.id)).count == sections.count)
  #expect(sections.map(\.entries.count) == [2, 2, 2, 2, 1, 1])
  #expect(sections.flatMap(\.entries) == entries)
}
