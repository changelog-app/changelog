import Core
import Foundation
import Testing

struct FeedTextTests {
  @Test func remoteEntryOneMinuteAheadReadsJustNow() {
    let now = Date(timeIntervalSinceReferenceDate: 900)
    #expect(FeedText.ago(now.addingTimeInterval(60), now: now) == "just now")
    #expect(FeedText.ago(now.addingTimeInterval(-60), now: now) == "1min ago")
    #expect(FeedText.ago(now.addingTimeInterval(-93_900), now: now) == "26h 5min ago")
  }

  @Test(arguments: [
    (0.0, "under 1 min", "under 1 minute"), (59.0, "under 1 min", "under 1 minute"),
    (60.0, "1min", "1 minute"), (3720.0, "1h 2min", "1 hour 2 minutes"),
  ])
  func pastDuration(seconds: TimeInterval, visible: String, spoken: String) {
    #expect(FeedText.pastDuration(seconds: seconds) == visible)
    #expect(FeedText.pastDuration(seconds: seconds, spoken: true) == spoken)
  }

  @Test func lastFeedLeadsWithTimeSinceEnd() {
    let now = Date(timeIntervalSinceReferenceDate: 900)
    let lines = FeedText.lastFeedLines(
      start: now.addingTimeInterval(-900), end: now.addingTimeInterval(-720), now: now,
      side: "right")
    #expect(
      [lines.ended, lines.duration, lines.side] == [
        "Ended 12min ago", "3min", "nursing, right side",
      ])
  }

  @Test func splitSummaryFormatsTotalSeparatelyFromSideTimes() throws {
    let start = Date(timeIntervalSinceReferenceDate: 900)
    let feed = CareEvent(date: start, kind: .nursingStart(side: .left))
    let split = try #require(
      Summary(events: [
        feed,
        CareEvent(
          date: start.addingTimeInterval(40), kind: .nursingSwitch(startID: feed.id, side: .right)),
        CareEvent(
          date: start.addingTimeInterval(110), kind: .nursingSwitch(startID: feed.id, side: .left)),
        CareEvent(date: start.addingTimeInterval(120), kind: .nursingStop(startID: feed.id)),
      ]).lastNursingSplit)
    let lines = FeedText.nursingSplitLines(split)
    #expect(lines.title == "Nursing, both sides, 2min")
    #expect(lines.inline == "Left under 1 min, right 1min")
    #expect(
      lines.spoken == "Nursing, both sides, 2 minutes total. Left under 1 minute. Right 1 minute.")
  }

  @Test func nilSideOffersSelection() {
    #expect(FeedText.sideAction(current: nil) == .set)
    #expect(FeedText.sideAction(current: "left") == .switchRight)
    #expect(FeedText.sideAction(current: "right") == .switchLeft)
  }
}
