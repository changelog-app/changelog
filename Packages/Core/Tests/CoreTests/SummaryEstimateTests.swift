import Foundation
import Testing

@testable import Core

struct SummaryEstimateTests {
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
        try await journal.append(event)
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
