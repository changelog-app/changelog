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
    (0.0, "under 1min"), (59.0, "under 1min"), (60.0, "1min"), (3720.0, "1h 2min"),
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
        "Ended 12min ago", "3min", "nursing, right side",
      ])
  }

  @Test func nilSideOffersSelection() {
    #expect(FeedText.sideAction(current: nil) == .set)
    #expect(FeedText.sideAction(current: "left") == .switchRight)
    #expect(FeedText.sideAction(current: "right") == .switchLeft)
  }
}
