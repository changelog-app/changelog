import Foundation
import Testing

@testable import Core

/// Large counts what its line draws, no more and no less.
struct WidgetTotalsTests {
  /// Half an hour after midnight in London. The line reaches back to 12:30 the day before.
  private let now = Date(timeIntervalSince1970: 1_767_571_200 + 1800)
  private let window = 12.0 * 3600

  private func event(_ seconds: Double, _ kind: CareEvent.Kind) -> CareEvent {
    CareEvent(date: now + seconds, kind: kind)
  }

  private func snapshot(_ events: [CareEvent], at date: Date? = nil) -> WidgetSnapshot {
    WidgetSnapshot(summary: Summary(events: events), generatedAt: date ?? now)
  }

  private func decode(_ json: String) throws -> WidgetSnapshot {
    try JSONDecoder().decode(WidgetSnapshot.self, from: Data(json.utf8))
  }

  @Test func countsBothSidesOfMidnightUpToTheLinesEdge() throws {
    let nursing = event(-7200, .nursingStart(side: .left))
    let shown = snapshot([
      event(-window - 1, .bottle(amount: Volume(value: 500, unit: .milliliters))),
      event(-window, .bottle(amount: Volume(value: 60, unit: .milliliters))),
      nursing, event(-6000, .nursingStop(startID: nursing.id)),
      event(-5000, .bottle(amount: nil)),
      event(-900, .bottle(amount: Volume(value: 1, unit: .fluidOunces))),
      event(-4000, .diaper(.wet)), event(-3000, .diaper(.dirty)), event(-60, .diaper(.mixed)),
      event(-50, .pump(amount: Volume(value: 80, unit: .milliliters), duration: 60)),
    ])
    let totals = try #require(shown.totals(now: now))
    #expect(totals.feeds == 4 && totals.wet == 2 && totals.dirty == 2)
    #expect(abs(totals.bottleTotal - 60 - 29.5735295625) < 0.000_001)
    // A minute later the oldest bottle leaves the line and the totals together.
    let next = try #require(shown.totals(now: now + 60))
    #expect(next.feeds == 3 && next.bottleTotal < 30)
    #expect(shown.visibleMarks(now: now + 60).count == shown.visibleMarks(now: now).count - 1)
    #expect(shown.totals(now: now + 13 * 3600)?.feeds == 0)
  }

  @Test(arguments: [(-3600.0, 1), (-43_200.0, 1), (-43_201.0, 0), (60.0, 0)])
  func runningFeedCountsFromItsStart(start: Double, feeds: Int) {
    let shown = snapshot([event(start, .nursingStart(side: nil))])
    #expect(shown.runningFeedStart != nil && shown.totals(now: now)?.feeds == feeds)
  }

  @Test func moreMarksThanFitHideTotalsUntilTheRestIsGone() {
    let full = snapshot((0..<48).map { event(Double($0) * -600, .diaper(.wet)) })
    let more = snapshot((0..<50).map { event(Double($0) * -600, .diaper(.wet)) })
    #expect(more.marks?.count == 48 && more.totals(now: now) == nil)
    // The two that didn't fit have left the line by then, and 48 is still right.
    let gone = now + window - 47 * 600
    #expect(more.totals(now: gone)?.wet == 48 && more.totals(now: gone - 1) == nil)
    #expect(full.totals(now: gone)?.wet == 48)
    #expect(
      snapshot((0..<47).map { event(Double($0) * -600, .diaper(.wet)) }).totals(now: now)?.wet == 47
    )
  }

  /// The partner's clock is five minutes ahead. The bottle joins line and totals when it's due.
  @Test func entryFromAFastClockCountsOnceItsTimeHasCome() throws {
    let bottle = CareEvent.Kind.bottle(amount: Volume(value: 120, unit: .milliliters))
    let events = [event(-600, .diaper(.wet)), event(300, bottle)]
    let content = try #require(WidgetContent(events: events, now: now, calendar: .current))
    #expect(content.marks.count == 2)
    let shown = snapshot(events)
    #expect(shown.totals(now: now)?.feeds == 0 && shown.visibleMarks(now: now).count == 1)
    let due = try #require(shown.totals(now: now + 300))
    #expect(due.feeds == 1 && due.bottleTotal == 120 && due.wet == 1)
    #expect(shown.visibleMarks(now: now + 300).count == 2)
  }

  @Test func clockSetBackHidesTotals() {
    let shown = snapshot([event(-60, .diaper(.wet))])
    #expect(shown.totals(now: now - 1) == nil && shown.totals(now: now)?.wet == 1)
  }

  /// The app's file before its first save after the update.
  @Test func olderFileKeepsItsCountsAndHidesTotals() throws {
    let marks = #""marks":[{"date":-60,"kind":"bottle"},{"date":-30,"kind":"nursing"}]"#
    let today = #""today":{"day":0,"feeds":2,"wet":0,"dirty":0,"bottleTotal":30}"#
    let zero = Date(timeIntervalSinceReferenceDate: 0)
    let old = try decode(#"{"generatedAt":0,\#(marks),\#(today)}"#)
    #expect(old.countsAreCurrent && old.totals(now: zero) == nil)
    // The bottle has left the line. Nothing unknown is on it.
    #expect(old.totals(now: zero + window - 40)?.feeds == 1)
    let afterPush = try decode(#"{"generatedAt":0,\#(marks)}"#)
    #expect(!afterPush.countsAreCurrent && afterPush.totals(now: zero) == nil)
    let beforeMarks = try decode(
      #"{"generatedAt":0,"recent":[{"date":-30,"kind":"nursing"}],\#(today)}"#)
    #expect(beforeMarks.countsAreCurrent && beforeMarks.totals(now: zero) == nil)
  }

  @Test func unknownStaysUnknownInTheFile() throws {
    let local = snapshot([event(-60, .diaper(.wet))])
    let remote = WidgetSnapshot(serverFeed: nil, serverDiaper: now - 30, changedAt: now)
    let merged = WidgetSnapshot.merging(
      remote: remote, known: nil, local: local, automaticEstimate: false)
    for shown in [local, merged] {
      let data = try JSONEncoder().encode(shown)
      #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: data) == shown)
    }
    #expect(merged.marks?.count == 2 && merged.totals(now: now) == nil)
  }
}
