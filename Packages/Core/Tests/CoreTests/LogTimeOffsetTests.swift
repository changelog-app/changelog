import Foundation
import Testing

@testable import Core

struct LogTimeOffsetTests {
  @Test func offsetsUseSaveTimeAndPreserveOffGridMinutes() {
    let opened = Date(timeIntervalSinceReferenceDate: 120_000)
    let saved = opened.addingTimeInterval(180)
    let offset = LogTimeOffset(minutes: 17)
    #expect(offset.date(at: saved) == opened.addingTimeInterval(-14 * 60))
    #expect(offset.steppedEarlier.minutes == 22)
    #expect(offset.steppedLater.minutes == 12)
    #expect(LogTimeOffset(minutes: 1438).steppedEarlier.minutes == 1440)
    #expect(LogTimeOffset(minutes: 2).steppedLater.minutes == 0)
    #expect(LogTimeOffset(minutes: Int.max).date(at: saved) == saved.addingTimeInterval(-86_400))
    #expect(LogTimeOffset(minutes: -1).date(at: saved) == saved)
  }

  @Test(arguments: [
    (0, "Now", "Now"),
    (15, "15min ago", "15 minutes ago"),
    (61, "1h 1min ago", "1 hour 1 minute ago"),
    (65, "1h 5min ago", "1 hour 5 minutes ago"),
    (1440, "24h ago", "24 hours ago"),
  ])
  func offsetLabels(minutes: Int, visual: String, spoken: String) {
    let offset = LogTimeOffset(minutes: minutes)
    #expect(offset.label == visual)
    #expect(offset.spokenLabel == spoken)
  }

  @Test func overlapScanCatchesShortSessionsBetweenSteps() {
    let now = Date(timeIntervalSinceReferenceDate: 120_000)
    let recentEnd = now.addingTimeInterval(-60)
    let recent = CareEvent(date: recentEnd, kind: .pump(amount: nil, duration: 180))
    let older = CareEvent(
      date: now.addingTimeInterval(-240), kind: .pump(amount: nil, duration: 60))
    let timeline = Timeline(events: [recent, older])
    let value = Entry.pump(
      end: LogTimeOffset().steppedEarlier.date(at: now), amount: nil,
      duration: 60)
    #expect(CorrectionValidator.logSessionIssue(value, timeline: timeline, now: now) == nil)
    let issue = CorrectionValidator.logSessionIssue(
      value, through: now, timeline: timeline, now: now)
    #expect(issue?.error == .overlapsPump)
    #expect(issue?.conflictingStart == recentEnd.addingTimeInterval(-180))
    #expect(issue?.conflictingEnd == recentEnd)
  }
}
