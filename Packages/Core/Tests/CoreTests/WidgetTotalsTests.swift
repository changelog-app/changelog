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

  /// The snapshot, and what the others' widgets make of the same entries.
  private func both(_ events: [CareEvent]) throws -> [WidgetSnapshot] {
    let content = try JSONEncoder().encode(
      #require(WidgetContent(events: events, now: now, calendar: .current)))
    let reply =
      "{\"last_feed_at_ms\":null,\"last_diaper_at_ms\":null,\"nursing_since_ms\":null,"
      + "\"updated_at_ms\":0,\"content\":" + (String(bytes: content, encoding: .utf8) ?? "") + "}"
    let own: [CareEvent] = []
    let phone = PhoneWidgetState(
      summary: Summary(events: own), revision: own.revision, estimate: .off,
      volumeUnit: .milliliters)
    return [
      snapshot(events),
      .showing(
        server: try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(reply.utf8)),
        known: nil, shared: own.revision, local: nil, phone: phone),
    ]
  }

  @Test func moreMarksThanFitHideTotals() throws {
    func diapers(_ count: Int) -> [CareEvent] {
      (0..<count).map { event(Double($0) * -600, .diaper(.wet)) }
    }
    for full in try both(diapers(48)) { #expect(full.totals(now: now)?.wet == 48) }
    for more in try both(diapers(49)) {
      #expect(more.marks?.count == 48 && more.countsAreCurrent)
      #expect([0, window, 2 * window].allSatisfy { more.totals(now: now + $0) == nil })
    }
  }

  /// The partner's clock is five minutes ahead. The bottle stays off the line, so once it's due it
  /// would be missing from the totals.
  @Test(arguments: [CareEvent.Kind.bottle(amount: nil), .nursingStart(side: .left)])
  func entryFromAFastClockHidesTotals(kind: CareEvent.Kind) throws {
    let ahead = event(300, kind)
    let ended = event(400, .nursingStop(startID: ahead.id))
    let isFeed = kind != .bottle(amount: nil)
    let events = [event(-600, .diaper(.wet)), ahead] + (isFeed ? [ended] : [])
    for shown in try both(events) {
      #expect(shown.marks?.map(\.kind) == [.diaper])
      #expect([0, 300, window].allSatisfy { shown.totals(now: now + $0) == nil })
    }
    // Nothing on the line or in the totals comes from these.
    let other = [event(300, .note("A synthetic note")), event(300, .pumpStart)]
    for shown in try both([events[0]] + other) { #expect(shown.totals(now: now)?.wet == 1) }
  }

  /// An entry only a newer build can read may be a feed.
  @Test func unreadableEntryHidesTotals() {
    let shown = WidgetSnapshot(
      summary: Summary(events: [event(-60, .diaper(.wet))]), generatedAt: now, preference: .off,
      calendar: .current, readsAll: false)
    #expect(shown.totals(now: now) == nil && shown.countsAreCurrent && shown.marks?.count == 1)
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
    // The bottle has left the line. That build didn't say if it left an entry out.
    #expect(old.totals(now: zero + window - 40) == nil)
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
