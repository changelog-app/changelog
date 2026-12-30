import Core
import Foundation
import Testing

struct EstimateStageTests {
  // April 11, 2001, 11:10 AM GMT.
  private let latest = Date(timeIntervalSinceReferenceDate: 8_680_200)

  private func bottle(_ date: Date) -> CareEvent {
    CareEvent(date: date, kind: .bottle(amount: nil))
  }

  private func estimate(
    _ events: [CareEvent], _ preference: EstimatePreference, now: Date
  ) -> FeedEstimate {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return Summary(events: events).nextFeedEstimate(
      preference: preference, now: now, calendar: calendar)
  }

  private func stage(
    _ events: [CareEvent], _ preference: EstimatePreference, minutes: Double
  ) -> EstimateStage {
    let now = latest + minutes * 60
    return estimate(events, preference, now: now).stage(now: now)
  }

  @Test(arguments: [EstimatePreference.fixed(180), .automatic(fallbackMinutes: 180)])
  func changesAtTheEstimateAndHalfAGapLater(preference: EstimatePreference) {
    let events = [bottle(latest)]
    #expect(stage(events, preference, minutes: 179) == .upcoming)
    #expect(stage(events, preference, minutes: 180) == .now)
    #expect(stage(events, preference, minutes: 269) == .now)
    #expect(stage(events, preference, minutes: 270) == .noFeed(since: latest))
    #expect(stage(events, preference, minutes: 1500) == .noFeed(since: latest))
  }

  @Test func learnedGapNamesTheLatestStartNotItsGroup() {
    let events = (0..<7).map { bottle(latest - Double($0) * 7200) } + [bottle(latest + 1200)]
    let result = estimate(events, .automatic(fallbackMinutes: 180), now: latest + 1200)
    #expect(result.basis == .learned)
    #expect(result.explanation.gap == 7200)
    #expect(stage(events, .automatic(fallbackMinutes: 180), minutes: 119) == .upcoming)
    #expect(stage(events, .automatic(fallbackMinutes: 180), minutes: 120) == .now)
    #expect(stage(events, .automatic(fallbackMinutes: 180), minutes: 179) == .now)
    #expect(
      stage(events, .automatic(fallbackMinutes: 180), minutes: 180)
        == .noFeed(since: latest + 1200))
  }

  @Test func oddGapsAndSecondsRoundUpToAWholeMinute() {
    // Half of 135 minutes is 67.5: the first whole minute past it is 68.
    let odd = [bottle(latest)]
    #expect(stage(odd, .fixed(135), minutes: 135 + 67.9) == .now)
    #expect(stage(odd, .fixed(135), minutes: 135 + 68) == .noFeed(since: latest))
    // People read 2:10 for a feed at 11:10:45, so the switch waits for no second.
    let late = [bottle(latest + 45)]
    #expect(stage(late, .fixed(180), minutes: 179.9) == .upcoming)
    #expect(stage(late, .fixed(180), minutes: 180) == .now)
    #expect(stage(late, .fixed(180), minutes: 270.9) == .now)
    #expect(stage(late, .fixed(180), minutes: 271) == .noFeed(since: latest + 45))
  }

  @Test func offNoFeedAndNursingNeverPass() {
    let nursing = CareEvent(date: latest + 60, kind: .nursingStart(side: .left))
    #expect(stage([bottle(latest)], .off, minutes: 900) == .upcoming)
    #expect(stage([], .fixed(180), minutes: 900) == .upcoming)
    #expect(stage([bottle(latest), nursing], .fixed(180), minutes: 900) == .upcoming)
  }

  @Test func followsLaterFeedsEditsDeletesAndUndo() {
    let first = bottle(latest)
    let second = bottle(latest + 200 * 60)
    #expect(stage([first], .fixed(180), minutes: 200) == .now)
    #expect(stage([first], .fixed(180), minutes: 300) == .noFeed(since: latest))
    #expect(stage([first, second], .fixed(180), minutes: 200) == .upcoming)
    #expect(stage([first, second], .fixed(180), minutes: 300) == .upcoming)
    let delete = CareEvent(
      date: latest + 201 * 60, kind: .correction(entryID: second.id, replacement: nil))
    #expect(stage([first, second, delete], .fixed(180), minutes: 300) == .noFeed(since: latest))
    let edit = CareEvent(
      date: latest + 201 * 60,
      kind: .correction(
        entryID: second.id, replacement: .bottle(date: latest + 30 * 60, amount: nil)))
    #expect(stage([first, second, edit], .fixed(180), minutes: 209) == .upcoming)
    #expect(stage([first, second, edit], .fixed(180), minutes: 210) == .now)
  }

  @Test func looksBackExactlySeventyTwoHours() {
    #expect(FeedEstimate.windowHours == 72)
    let recent = (0..<5).map { bottle(latest - Double($0) * 7200) }
    for (start, count) in [(latest - 72 * 3600, 6), (latest - 72 * 3600 - 1, 5)] {
      let result = estimate(
        recent + [bottle(start)], .automatic(fallbackMinutes: 180), now: latest)
      #expect(result.explanation.countedStarts.count == count)
    }
  }
}
