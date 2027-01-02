import Foundation
import Testing

@testable import Core

private func time(_ seconds: Int) -> Date {
  Date(timeIntervalSinceReferenceDate: Double(seconds))
}

private func correct(
  _ original: CareEvent, _ replacement: Entry?, after history: [CareEvent] = []
) -> CareEvent {
  // Like the App: an edit records what it saw, so same-millisecond edits stay ordered.
  let observed = Timeline.observedIDs(for: original.id, in: history)
  return CareEvent(
    kind: .correction(entryID: original.id, replacement: replacement, observed: observed))
}

@Test func observationsIncludeOnlyTheTargetHistoryEvenAfterDeletionOrUndo() {
  let nursing = CareEvent(kind: .nursingStart(side: .left))
  let pump = CareEvent(kind: .pumpStart)
  let pastPump = CareEvent(kind: .pump(amount: nil, duration: nil))
  let change = CareEvent(kind: .nursingSwitch(startID: nursing.id, side: .right))
  let stopFeed = CareEvent(kind: .nursingStop(startID: nursing.id))
  let stopPump = CareEvent(kind: .pumpStop(startID: pump.id))
  let volume = Volume(value: 2, unit: .fluidOunces)
  let amount = CareEvent(kind: .pumpAmount(stopID: stopPump.id, amount: volume))
  let pastAmount = CareEvent(kind: .pumpAmount(stopID: pastPump.id, amount: volume))
  let undo = CareEvent(kind: .stopUndone(stopID: stopPump.id))
  let delete = correct(nursing, nil)
  let events = [
    nursing, pump, pastPump, change, stopFeed, stopPump, amount, pastAmount, undo, delete,
  ]
  #expect(
    Timeline.observedIDs(for: nursing.id, in: events)
      == [nursing, change, stopFeed, delete].map(\.id))
  #expect(
    Timeline.observedIDs(for: pump.id, in: events) == [pump, stopPump, amount, undo].map(\.id))
  #expect(Timeline.observedIDs(for: pastPump.id, in: events) == [pastPump.id, pastAmount.id])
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

@Test func timelineAndLastPumpUseThePumpsStartAfterCorrectionsAndDeletion() {
  let long = CareEvent(date: time(300), kind: .pump(amount: nil, duration: 200))
  let recent = CareEvent(date: time(240), kind: .pump(amount: nil, duration: nil))
  let bottle = CareEvent(date: time(200), kind: .bottle(amount: nil, milk: .formula))
  var events = [long, recent, bottle]
  let timeline = Timeline(events: events)
  #expect(timeline.entries.map(\.id) == [recent.id, bottle.id, long.id])
  #expect(timeline.entries.last?.value.date == time(100))
  #expect(Summary(timeline: timeline).lastPump?.id == recent.id)
  let volume = Volume(value: 3, unit: .fluidOunces)
  let revised = Entry.pump(end: time(150), amount: volume, duration: 20)
  events.append(correct(long, revised, after: events))
  #expect(Summary(events: events).lastPump?.id == recent.id)
  #expect(Timeline(events: events).entries.last?.value == revised)
  events.append(correct(long, nil, after: events))
  #expect(Summary(events: events).lastPumpAmount == nil)
  events.append(correct(long, revised, after: events))
  #expect(Summary(events: events).lastPumpAmount == volume)
}

@Test func pumpCorrectionsAllowConcurrentNursingButRejectPumpOverlaps() {
  let target = CareEvent(date: time(0), kind: .pump(amount: nil, duration: nil))
  let nursing = CareEvent(date: time(60), kind: .nursingStart(side: nil))
  let pumping = CareEvent(date: time(120), kind: .pumpStart)
  let history = [target, nursing, pumping]
  func validate(end: Int, duration: Double?) -> CorrectionError? {
    CorrectionValidator.validate(
      entryID: target.id, replacement: .pump(end: time(end), amount: nil, duration: duration),
      events: history, now: time(200))
  }
  #expect(validate(end: 120, duration: 60) == nil)
  #expect(validate(end: 121, duration: 60) == .overlapsPump)
  #expect(validate(end: 201, duration: 60) == .inFuture)
  #expect(validate(end: 120, duration: -1) == .endBeforeStart)
  #expect(validate(end: 180, duration: nil) == nil)
}

@Test func timeEditsKeepSwitchesAndSideEditsReplaceThem() {
  let start = CareEvent(date: time(0), kind: .nursingStart(side: .left))
  let change = CareEvent(date: time(60), kind: .nursingSwitch(startID: start.id, side: .right))
  let finished = Entry.nursing(start: time(10), end: time(120), side: .right)
  var events = [start, change, correct(start, finished, after: [start, change])]
  let edited = Summary(events: events)
  #expect(edited.openNursing == nil)
  #expect(edited.lastNursing?.kind == .nursingStart(side: .left))
  #expect(edited.lastNursing?.date == time(10))
  #expect(edited.lastNursingEnd == time(120))
  #expect(edited.lastNursingSide == .both)
  events.append(correct(start, nil, after: events))
  #expect(Timeline(events: events).entries.isEmpty)
  events.append(correct(start, finished, after: events))
  #expect(Timeline(events: events).nursingSwitches(for: start.id) == [change])
  events.append(
    correct(start, .nursing(start: time(10), end: time(120), side: .both), after: events))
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

struct LastPumpTests {
  private static let volume = Volume(value: 90, unit: .milliliters)

  @Test(
    arguments: [
      ([], nil), ([nil], nil), ([754], 12), ([nil, 1200, 600], 20), ([5400], 90),
      ([7200, 59, 1200], 20), ([7200], nil),
    ] as [([TimeInterval?], Int?)])
  func lengthIsTheNewestOneFromOneToNinetyMinutes(lengths: [TimeInterval?], minutes: Int?) {
    let events = lengths.enumerated().map { index, length in
      CareEvent(date: time(-20_000 * index), kind: .pump(amount: nil, duration: length))
    }
    let summary = Summary(events: events)
    #expect(summary.lastPumpLength == minutes)
    #expect(summary.pumpCountBack == minutes ?? 15)
  }

  @Test func newestStartWinsOverNewestEnd() {
    let long = CareEvent(date: time(3600), kind: .pump(amount: nil, duration: 3600))
    let late = CareEvent(date: time(1200), kind: .pump(amount: Self.volume, duration: 600))
    let summary = Summary(events: [late, long])
    #expect(summary.lastPump?.id == late.id)
    #expect(summary.lastPumpAmount == Self.volume)
    #expect(summary.lastPumpLength == 10)
  }

  @Test func ringOverlapNamesThePumpsStart() {
    let timeline = Timeline(
      events: [CareEvent(date: time(3600), kind: .pump(amount: nil, duration: 1200))])
    let rejection = CorrectionValidator.shortcutError(
      for: CareEvent(date: time(3000), kind: .pump(amount: nil, duration: nil)),
      timeline: timeline, now: time(4000))
    #expect(rejection?.error == .overlapsPump)
    #expect(rejection?.boundary == time(2400))
  }
}
