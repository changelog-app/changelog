import Foundation
import Testing

@testable import Core

struct SummaryEstimateTests {
  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }

  private func minute(_ offset: Int) -> Date {
    Date(timeIntervalSinceReferenceDate: TimeInterval(offset * 60))
  }

  private func bottles(_ starts: [Int]) -> [CareEvent] {
    starts.map { CareEvent(date: minute($0), kind: .bottle(amount: nil)) }
  }

  private func checkAutomatic(
    _ events: [CareEvent], now: Date, calendar: Calendar? = nil,
    expected: NextFeedEstimate, basis: FeedEstimate.Basis?,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let calendar = calendar ?? utc
    let preference = EstimatePreference.automatic(fallbackMinutes: 180)
    let timeline = Timeline(events: events)
    let summary = Summary(timeline: timeline)
    let result = summary.nextFeedEstimate(
      preference: preference, now: now, calendar: calendar)
    #expect(result.estimate == expected, sourceLocation: sourceLocation)
    #expect(result.basis == basis, sourceLocation: sourceLocation)
    let snapshot = WidgetSnapshot(
      summary: summary, generatedAt: now, preference: preference, calendar: calendar)
    let window = now.addingTimeInterval(-86400)..<now.addingTimeInterval(86400)
    let line = DayLineModel(
      window: window, entries: timeline.entries, runningIDs: [])
    let date: Date? = if case .around(let date) = expected { date } else { nil }
    #expect(line.estimate(result.estimate, isCurrent: true) == date, sourceLocation: sourceLocation)
    #expect(snapshot.nextFeedAround == date, sourceLocation: sourceLocation)
  }

  @Test func deleteAndRestoreRecomputeWithoutMovingNewestFeed() {
    var events = bottles([0, 150, 300, 450, 600, 750, 765])
    let expected = NextFeedEstimate.around(minute(900))
    checkAutomatic(events, now: minute(800), expected: expected, basis: .learned)
    checkAutomatic(events, now: minute(950), expected: expected, basis: .learned)
    let removed = events[2]
    let deletion = CareEvent(
      date: minute(770), kind: .correction(entryID: removed.id, replacement: nil))
    events.append(deletion)
    checkAutomatic(events, now: minute(800), expected: .around(minute(945)), basis: .learning)
    events.append(
      CareEvent(
        date: minute(780),
        kind: .correction(
          entryID: removed.id, replacement: .bottle(date: removed.date, amount: nil),
          observed: [removed.id, deletion.id])))
    checkAutomatic(events, now: minute(800), expected: expected, basis: .learned)
  }

  @Test func lateCorrectionMatchesCleanReplayAcrossDeliveries() {
    let clean = bottles([0, 150, 300, 450, 600, 750, 765])
    var events = clean
    events[2] = CareEvent(date: minute(-4000), kind: .bottle(amount: nil))
    checkAutomatic(events, now: minute(800), expected: .around(minute(945)), basis: .learning)
    let edit = CareEvent(
      date: minute(790),
      kind: .correction(entryID: events[2].id, replacement: .bottle(date: minute(300), amount: nil))
    )
    let corrected = events + [edit]
    for batch in [clean, corrected, Array(corrected.reversed()), corrected + corrected] {
      checkAutomatic(batch, now: minute(800), expected: .around(minute(900)), basis: .learned)
    }
  }

  @Test func groupsFromFirstStartAndAdmitsFutureFeedOnlyWhenItStarts() {
    let events = bottles([-120, -90, -60, -30, 0, 29, 30, 55, 120])
    checkAutomatic(events, now: minute(119), expected: .around(minute(60)), basis: .learned)
    checkAutomatic(events, now: minute(120), expected: .around(minute(150)), basis: .learned)
    #expect(Timeline(events: events).entries.count == events.count)
  }

  @Test func groupsBeforeCuttingInclusiveWindowAtNewestGroupNotNow() {
    // Eight groups over more than 2.6 days: only the ninth, at the edge, makes three a day.
    let recent = bottles([470, 3420, 3570, 3720, 3870, 4020, 4170, 4320, 4330])
    checkAutomatic(
      bottles([0]) + recent, now: minute(4440), expected: .around(minute(4470)), basis: .learned)
    let outside = CareEvent(date: minute(0).addingTimeInterval(-1), kind: .bottle(amount: nil))
    for first in [[outside], [outside] + bottles([0])] {
      checkAutomatic(
        first + recent, now: minute(4440), expected: .around(minute(4510)), basis: .learning)
    }
  }

  @Test func sparseMedianFallsBackFromLatestUngroupedStartOnlyAboveCutoff() {
    checkAutomatic(
      bottles([0, 270, 540, 810, 1080, 1350, 1365]), now: minute(1365),
      expected: .around(minute(1620)), basis: .learned)
    let sparse = bottles([0, 271, 542, 813, 1084, 1355, 1370])
    checkAutomatic(
      sparse, now: minute(1370), expected: .around(minute(1550)), basis: .learning)
    let longer = Summary(events: sparse).nextFeedEstimate(
      preference: .automatic(fallbackMinutes: 210), now: minute(1370), calendar: utc)
    #expect(longer.estimate == .around(minute(1626)))
    #expect(longer.basis == .learned)
  }

  @Test func longNightsDoNotHideRegularDaytimeFeeds() {
    // Five feeds per day. Overall median 300 min, daytime and evening median 270.
    let starts = [360, 600, 840, 1140, 1440, 1800, 2040, 2280, 2580, 2880, 3240]
    checkAutomatic(
      bottles(starts), now: minute(3240), expected: .around(minute(3500)), basis: .learned)
  }

  @Test func nineStartsCannotOverrideSparseMedian() {
    let starts = [320, 600, 840, 1140, 1440, 1800, 2040, 2280, 2880]
    checkAutomatic(
      bottles(starts), now: minute(2880), expected: .around(minute(3060)), basis: .learning)
  }

  @Test func oneMissedMidnightFeedKeepsTheMorningEstimate() {
    let starts = [360, 600, 840, 1140, 1800, 2040, 2280, 2580, 2880, 3240]
    checkAutomatic(
      bottles(starts), now: minute(3240), expected: .around(minute(3500)), basis: .learned)
  }

  @Test func averagesMiddleGapsAndResistsMissedFeed() {
    checkAutomatic(
      bottles([0, 60, 150, 270, 420, 600, 810]), now: minute(810),
      expected: .around(minute(945)), basis: .learned)
    checkAutomatic(
      bottles([0, 150, 300, 750, 900, 1050]), now: minute(1050),
      expected: .around(minute(1200)), basis: .learned)
  }

  @Test(arguments: [6, 17, 21])
  func weightsThreeGapsButNotTwoAtLocalBandStart(hour: Int) {
    // Overall median 180. Three gaps start in the anchor band: 45, 45, 720.
    let start = hour * 60
    let anchor = start + 1440
    let events = bottles([start, start + 45, start + 90, start + 810, start + 990, anchor])
    checkAutomatic(
      events, now: minute(anchor), expected: .around(minute(anchor + 90)), basis: .learned)
    var two = events
    two[0] = CareEvent(date: minute(start).addingTimeInterval(-1), kind: .bottle(amount: nil))
    checkAutomatic(
      two, now: minute(anchor), expected: .around(minute(anchor + 180)), basis: .learned)
  }

  @Test(arguments: ["2026-03-08T03:00:00Z", "2026-11-01T02:00:00Z"])
  func daylightSavingChangesWallTimeButTravelReassignsBands(origin: String) throws {
    var pacific = utc
    pacific.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let start = try Date.ISO8601FormatStyle().parse(origin)
    func at(_ minutes: Int) -> Date { start.addingTimeInterval(TimeInterval(minutes * 60)) }
    let events = [0, 120, 240, 330, 390, 465].map {
      CareEvent(date: at($0), kind: .bottle(amount: nil))
    }
    // Last gap crosses the clock change. Overall median 90, overnight 82.5, UTC day 75.
    checkAutomatic(
      events, now: at(465), calendar: pacific, expected: .around(at(550)), basis: .learned)
    checkAutomatic(events, now: at(465), calendar: utc, expected: .around(at(545)), basis: .learned)
  }

  @Test func completedNursingCountsOnceAcrossSideSwitchesUndoAndRestop() {
    let start = CareEvent(date: minute(750), kind: .nursingStart(side: .left))
    let stop = CareEvent(date: minute(800), kind: .nursingStop(startID: start.id))
    var events =
      bottles([0, 150, 300]) + [
        CareEvent(date: minute(450), kind: .bottle(amount: nil, milk: .formula)),
        CareEvent(date: minute(600), kind: .bottle(amount: nil, milk: .breastMilk)),
        start,
        CareEvent(date: minute(785), kind: .nursingSwitch(startID: start.id, side: .right)),
        CareEvent(date: minute(790), kind: .nursingSwitch(startID: start.id, side: .left)),
        stop,
      ]
    checkAutomatic(events, now: minute(850), expected: .around(minute(900)), basis: .learned)
    events.append(CareEvent(date: minute(805), kind: .stopUndone(stopID: stop.id)))
    checkAutomatic(events, now: minute(850), expected: .running, basis: nil)
    events.append(CareEvent(date: minute(810), kind: .nursingStop(startID: start.id)))
    checkAutomatic(events, now: minute(850), expected: .around(minute(900)), basis: .learned)
  }

  @Test func ignoresNonFeedsAndUsesConfiguredFallbackUntilLearned() {
    let events =
      bottles([121]) + [
        CareEvent(date: minute(10), kind: .diaper(.wet)),
        CareEvent(date: minute(20), kind: .note("Synthetic")),
        CareEvent(
          date: minute(30), kind: .growth(.init(weight: .init(value: 4, unit: .kilograms)))),
        CareEvent(date: minute(40), kind: .pump(amount: nil, duration: 60)),
        CareEvent(date: minute(50), kind: .pumpStart),
      ]
    checkAutomatic(events, now: minute(120), expected: .noFeed, basis: nil)
    let summary = Summary(events: events + bottles([0, 15]))
    let result = summary.nextFeedEstimate(
      preference: .automatic(fallbackMinutes: 150), now: minute(120), calendar: utc)
    #expect(result.estimate == .around(minute(165)))
    #expect(result.basis == .learning)
  }

  @Test func fixedAndOffOverrideLearnedPattern() {
    let summary = Summary(events: bottles([0, 150, 300, 450, 600, 750, 765]))
    let fixed = summary.nextFeedEstimate(preference: .fixed(120), now: minute(800), calendar: utc)
    #expect(fixed.estimate == summary.nextFeedEstimate(intervalMinutes: 120))
    #expect(fixed.basis == .fixed)
    let off = summary.nextFeedEstimate(preference: .off, now: minute(800), calendar: utc)
    #expect(off.estimate == .off)
    #expect(off.basis == nil)
  }

  @Test func decodesLegacySnapshotWithEstimate() throws {
    let data = Data(#"{"generatedAt":48000,"nextFeedAround":54000}"#.utf8)
    let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    #expect(snapshot.nextFeedAround == minute(900))
  }

  @Test func pumpEventsNeverChangeFeedEstimateEvenAfterReopen() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let previousAmount = Volume(value: 90, unit: .milliliters)
      try await journal.append(CareEvent(kind: .pump(amount: previousAmount, duration: 60)))
      #expect(
        try await Summary(events: journal.load()).nextFeedEstimate(intervalMinutes: 150) == .noFeed)
      let bottle = CareEvent(kind: .bottle(amount: nil, milk: .breastMilk))
      let pump = CareEvent(kind: .pumpStart)
      let stop = CareEvent(kind: .pumpStop(startID: pump.id))
      let amount = CareEvent(
        kind: .pumpAmount(stopID: stop.id, amount: Volume(value: 75, unit: .milliliters)))
      let expected = NextFeedEstimate.around(bottle.date.addingTimeInterval(150 * 60))
      for event in [bottle, pump, stop, amount, CareEvent(kind: .stopUndone(stopID: stop.id))] {
        try await journal.appendUnchecked(event)
        let summary = try await Summary(events: Journal(url: url).load())
        #expect(summary.nextFeedEstimate(intervalMinutes: 150) == expected)
        #expect(summary.lastBottle == bottle && summary.lastNursing == nil)
        if event == stop { #expect(summary.lastPumpAmount == previousAmount) }
      }
    }
  }

  @Test(arguments: [
    ("2026-01-01T14:45:00Z", "2026-01-01T17:15:00Z"),
    ("2026-01-01T23:00:00Z", "2026-01-02T01:30:00Z"),
  ])
  func addsIntervalToBottleStart(start: String, expected: String) throws {
    let style = Date.ISO8601FormatStyle()
    let bottle = CareEvent(date: try style.parse(start), kind: .bottle(amount: nil))
    let estimate = try style.parse(expected)
    #expect(Summary(events: [bottle]).nextFeedEstimate(intervalMinutes: 150) == .around(estimate))
  }

  @Test(arguments: [true, false])
  func usesLatestStartEvenWhenNursingEndsLast(bottleIsLater: Bool) {
    let start = Date(timeIntervalSince1970: 3600)
    let nursing = CareEvent(date: start, kind: .nursingStart(side: .left))
    let bottle = CareEvent(
      date: start.addingTimeInterval(bottleIsLater ? 600 : -600), kind: .bottle(amount: nil))
    let stop = CareEvent(
      date: start.addingTimeInterval(1200), kind: .nursingStop(startID: nursing.id))
    let events = bottleIsLater ? [nursing, bottle, stop] : [bottle, nursing, stop]
    let expected = (bottleIsLater ? bottle.date : start).addingTimeInterval(9000)
    #expect(Summary(events: events).nextFeedEstimate(intervalMinutes: 150) == .around(expected))
  }

  @Test func showsNoEstimateWithoutAnIntervalOrFeed() {
    let summary = Summary(events: [CareEvent(kind: .diaper(.wet))])
    #expect(summary.nextFeedEstimate(intervalMinutes: -1) == .off)
    #expect(summary.nextFeedEstimate(intervalMinutes: 0) == .off)
    #expect(summary.nextFeedEstimate(intervalMinutes: 150) == .noFeed)
  }

  @Test func hidesEstimateWhileNursing() {
    let summary = Summary(events: [
      CareEvent(kind: .bottle(amount: nil)),
      CareEvent(kind: .nursingStart(side: .right)),
    ])
    #expect(summary.nextFeedEstimate(intervalMinutes: 150) == .running)
    #expect(summary.nextFeedEstimate(intervalMinutes: 0) == .running)
  }
}
