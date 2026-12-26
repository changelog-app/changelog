import Foundation
import Testing

@testable import Core

/// Another device changed the log. This phone's widget has the new times, not yet the entries.
struct WidgetSnapshotSharedTests {
  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  private func server(feed: Double?, diaper: Double?, changed: Double) -> WidgetSnapshot {
    WidgetSnapshot(
      serverFeed: feed.map { noon + $0 * 60 }, serverDiaper: diaper.map { noon + $0 * 60 },
      changedAt: noon + changed * 60)
  }

  private func phone(_ kinds: [(Double, CareEvent.Kind)], at minutes: Double) -> WidgetSnapshot {
    WidgetSnapshot(
      summary: Summary(events: kinds.map { CareEvent(date: noon + $0 * 60, kind: $1) }),
      generatedAt: noon + minutes * 60, intervalMinutes: 180)
  }

  private func merging(
    remote: WidgetSnapshot, known: WidgetSnapshot?, local: WidgetSnapshot?, automatic: Bool = false
  ) -> WidgetSnapshot {
    .merging(remote: remote, known: known, local: local, automaticEstimate: automatic)
  }

  private var bottle: CareEvent.Kind { .bottle(amount: Volume(value: 90, unit: .milliliters)) }

  @Test func remoteDiaperLeavesThisPhonesTimersAlone() throws {
    let local = phone(
      [(-90, bottle), (-60, .diaper(.dirty)), (-10, .nursingStart(side: .left)), (-5, .pumpStart)],
      at: 0)
    let shown = merging(
      remote: server(feed: -90, diaper: 2, changed: 2),
      known: server(feed: -90, diaper: -60, changed: -60), local: local)
    #expect(shown.runningFeedStart == noon - 600 && shown.runningFeedSide == .left)
    #expect(shown.runningPumpStart == noon - 300)
    #expect(shown.lastFeedStart == local.lastFeedStart && shown.lastFeed == local.lastFeed)
    #expect(shown.lastDiaper == noon + 120 && shown.lastDiaperKind == nil)
    #expect(shown.marks?.map(\.date) == [noon - 5400, noon - 3600, noon + 120])
    #expect(shown.totals(now: noon) == nil && !shown.countsAreCurrent)
  }

  @Test func remoteFeedMovesTheEstimateAndKeepsTheDayLine() throws {
    let local = phone([(-120, bottle), (-60, .diaper(.wet))], at: 0)
    #expect(local.nextFeedAround == noon + 3600)
    let shown = merging(
      remote: server(feed: 5, diaper: -60, changed: 5),
      known: server(feed: -120, diaper: -60, changed: -60), local: local)
    #expect(shown.lastFeedStart == noon + 300 && shown.lastFeed == nil)
    #expect(shown.nextFeedAround == noon + 300 + 3 * 3600)
    #expect(shown.lastDiaper == local.lastDiaper && shown.lastDiaperKind == nil)
    #expect(shown.marks == local.marks && shown.recent == local.recent)
    #expect(shown.totals(now: noon) == nil)
  }

  @Test func caughtUpPhoneKeepsItsOwnSnapshot() {
    // A bottle logged offline is newer than anything the server has.
    let local = phone([(-120, bottle), (-5, bottle)], at: 0)
    let known = server(feed: -120, diaper: nil, changed: -120)
    #expect(merging(remote: known, known: known, local: local) == local)
  }

  @Test func unsentEntriesWinOverOlderServerTimes() {
    let local = phone([(-120, bottle), (-60, .diaper(.wet)), (-5, bottle)], at: 0)
    let shown = merging(
      remote: server(feed: -120, diaper: -2, changed: 1),
      known: server(feed: -120, diaper: -60, changed: -60), local: local)
    #expect(shown.lastFeedStart == noon - 300 && shown.lastFeed == local.lastFeed)
    #expect(shown.nextFeedAround == local.nextFeedAround)
    #expect(shown.lastDiaper == noon - 120)

    let both = merging(
      remote: server(feed: -3, diaper: -60, changed: 1),
      known: server(feed: -120, diaper: -60, changed: -60), local: local)
    #expect(both.lastFeedStart == noon - 180)
  }

  @Test func remoteRemovalDropsOnlyLaterMarks() {
    let local = phone([(-240, bottle), (-120, bottle), (-60, .diaper(.wet))], at: 0)
    let shown = merging(
      remote: server(feed: -240, diaper: nil, changed: 1),
      known: server(feed: -120, diaper: -60, changed: -60), local: local)
    #expect(shown.lastFeedStart == noon - 4 * 3600 && shown.lastDiaper == nil)
    #expect(shown.nextFeedAround == noon - 3600)
    #expect(shown.marks?.map(\.date) == [noon - 4 * 3600])
    #expect(shown.recent?.map(\.date) == [noon - 4 * 3600])
  }

  @Test func changeWithTheSameTimesHidesWhatItCanHaveChanged() {
    // Another device logged an older feed or edited this one. The times agree; the rest may not.
    let local = phone([(-120, bottle)], at: 0)
    let known = server(feed: -120, diaper: nil, changed: -120)
    let shown = merging(
      remote: server(feed: -120, diaper: nil, changed: 1), known: known, local: local)
    #expect(shown.lastFeedStart == local.lastFeedStart && shown.lastFeed == nil)
    #expect(shown.nextFeedAround == local.nextFeedAround)
    #expect(local.totals(now: noon)?.feeds == 1 && shown.totals(now: noon) == nil)
  }

  @Test func aChangeLessThanAMillisecondLaterStillHidesTotals() {
    let local = phone([(-120, bottle)], at: 0)
    func at(_ seconds: Double) -> WidgetSnapshot {
      WidgetSnapshot(serverFeed: noon - 7200, serverDiaper: nil, changedAt: noon + seconds)
    }
    #expect(merging(remote: at(0.124), known: at(0.123), local: local).totals(now: noon) == nil)
    #expect(merging(remote: at(0.123), known: at(0.123), local: local) == local)
  }

  @Test func anEarlierDiaperIsNotDrawnTwice() {
    // The latest diaper was removed elsewhere. The one before it already has its mark.
    let local = phone([(-90, .diaper(.wet)), (-30, .diaper(.dirty))], at: 0)
    let shown = merging(
      remote: server(feed: nil, diaper: -90, changed: 1),
      known: server(feed: nil, diaper: -30, changed: -30), local: local)
    #expect(shown.marks?.map(\.date) == [noon - 5400])
    #expect(shown.recent?.map(\.date) == [noon - 5400])
  }

  @Test(arguments: [(-100.0, false), (-90, true), (5, true)])
  func automaticEstimateMovesOnlyWithANewGroupOfFeeds(_ feed: Double, _ moves: Bool) {
    let local = phone([(-120, bottle), (-110, bottle)], at: 0)
    let shown = merging(
      remote: server(feed: feed, diaper: nil, changed: 5),
      known: server(feed: -110, diaper: nil, changed: -60), local: local, automatic: true)
    #expect(shown.lastFeedStart == noon + feed * 60)
    #expect(
      shown.nextFeedAround
        == local.nextFeedAround?.addingTimeInterval(moves ? (feed + 110) * 60 : 0))
  }

  @Test func withoutALocalSnapshotOnlyTheTimesShow() {
    let remote = server(feed: 1, diaper: 2, changed: 2)
    #expect(merging(remote: remote, known: nil, local: nil) == remote)
    let local = phone([(-10, .nursingStart(side: nil))], at: 0)
    let first = merging(remote: remote, known: nil, local: local)
    #expect(first.runningFeedStart == noon - 600 && first.lastFeedStart == noon + 60)
  }
}
