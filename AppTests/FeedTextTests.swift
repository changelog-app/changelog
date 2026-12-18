import Foundation
import Testing

struct FeedTextTests {
  @Test func remoteEntryOneMinuteAheadReadsJustNow() {
    let now = Date(timeIntervalSinceReferenceDate: 900)
    #expect(FeedText.ago(now.addingTimeInterval(60), now: now) == "just now")
    #expect(FeedText.ago(now.addingTimeInterval(-60), now: now) == "1 min ago")
  }

  @Test(arguments: [
    (0.0, "under 1 min"), (59.0, "under 1 min"), (60.0, "1 min"), (3720.0, "1 h 2 min"),
  ])
  func pastDuration(seconds: TimeInterval, expected: String) {
    #expect(FeedText.pastDuration(seconds: seconds) == expected)
  }

  @Test func lastFeedLeadsWithTimeSinceEnd() {
    let now = Date(timeIntervalSinceReferenceDate: 900)
    let lines = FeedText.lastFeedLines(
      start: now.addingTimeInterval(-900), end: now.addingTimeInterval(-720), now: now,
      side: "right")
    #expect(
      [lines.ended, lines.duration, lines.side] == [
        "Ended 12 min ago", "3 min", "nursing, right side",
      ])
  }

  @Test func nilSideOffersSelection() {
    #expect(FeedText.sideAction(current: nil) == .set)
    #expect(FeedText.sideAction(current: "left") == .switchRight)
    #expect(FeedText.sideAction(current: "right") == .switchLeft)
  }
}
