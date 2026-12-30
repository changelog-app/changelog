import Foundation
import Testing

@testable import Core

struct FeedEstimateExplanationTests {
  private func minute(_ offset: Int) -> Date {
    Date(timeIntervalSinceReferenceDate: TimeInterval(offset * 60))
  }

  private func estimate(
    _ starts: [Int], preference: EstimatePreference = .automatic(fallbackMinutes: 180),
    running: Bool = false
  ) -> FeedEstimate {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let now = minute(starts.max() ?? 0)
    var events = starts.map { CareEvent(date: minute($0), kind: .bottle(amount: nil)) }
    if running { events.append(CareEvent(date: now, kind: .nursingStart(side: .left))) }
    return Summary(events: events).nextFeedEstimate(
      preference: preference, now: now, calendar: calendar)
  }

  @Test func sparseWindowMergesFromFirstStartAndFallsBackFromLatestRawStart() {
    let result = estimate([-1, 0, 30, 59, 60, 4320, 4335])
    let evidence = result.explanation
    #expect(result.estimate == .around(minute(4515)))
    #expect(result.basis == .learning)
    #expect(evidence.countedStarts == [30, 60, 4320].map(minute))
    #expect(evidence.mergedStartCount == 2)
    #expect(evidence.latestStart == minute(4335))
    #expect(evidence.anchor == minute(4335))
    #expect(evidence.fallbackMinutes == 180)
    #expect(evidence.learningReason == .tooFewFeeds(count: 3, need: 9))
    #expect(evidence.overallMedian == nil)
    #expect(evidence.longGapCutoff == nil)
    #expect(evidence.gaps.isEmpty)
    #expect(estimate([0, 4320]).explanation.countedStarts == [0, 4320].map(minute))
  }

  @Test func approvedExampleExplainsTheThreeDaytimeGaps() {
    let start = 13 * 60 + 10
    let offsets = [995, 825, 665, 515, 375, 255, 130, 0]
    let result = estimate(offsets.map { start - $0 })
    #expect(result.estimate == .around(minute(15 * 60 + 20)))
    #expect(result.basis == .learned)
    #expect(result.explanation.overallMedian == 8400.0)
    #expect(result.explanation.bandMedian == 7500.0)
    #expect(result.explanation.interval == 7800.0)
    #expect(
      result.explanation.gaps.map(\.countsForBand) == [
        false, false, false, false, true, true, true,
      ])
  }

  @Test(arguments: [
    (6, FeedEstimate.Explanation.Band.day),
    (17, .evening),
    (21, .overnight),
  ])
  func weightsThreeBandGapsButNotTwo(hour: Int, band: FeedEstimate.Explanation.Band) {
    let start = hour * 60
    let anchor = start + 1440
    let starts = [start, start + 45, start + 90, start + 810, start + 990, anchor, anchor + 20]
    let learned = estimate(starts)
    #expect(learned.estimate == .around(minute(anchor + 90)))
    #expect(learned.basis == .learned)
    #expect(learned.explanation.anchor == minute(anchor))
    #expect(learned.explanation.latestStart == minute(anchor + 20))
    #expect(learned.explanation.band == band)
    #expect(learned.explanation.bandGapCount == 3)
    #expect(learned.explanation.bandMedian == 2700.0)
    #expect(learned.explanation.overallMedian == 10800.0)
    #expect(learned.explanation.interval == 5400.0)
    #expect(learned.explanation.gaps.map(\.countsForBand) == [true, true, true, false, false])
    #expect(
      learned.explanation.gaps.map(\.duration) == [45, 45, 720, 180, 450].map { Double($0 * 60) })
    #expect(learned.explanation.learningReason == nil)

    var two = starts
    two[0] -= 1
    let overall = estimate(two)
    #expect(overall.estimate == .around(minute(anchor + 180)))
    #expect(overall.basis == .learned)
    #expect(overall.explanation.bandGapCount == 2)
    #expect(overall.explanation.bandMedian == nil)
    #expect(overall.explanation.interval == 10800.0)
  }

  @Test(arguments: [
    (
      Array(stride(from: 0, through: 2400, by: 300)),
      FeedEstimate.Explanation.LearningReason.longGapsTooFewFeeds(count: 9, need: 10)
    ),
    (
      [1260, 1290, 1320, 1350, 1640, 1930, 2700, 2990, 3280, 4140],
      .longGapsTooFewDaytimeGaps(count: 2, need: 3)
    ),
    (Array(stride(from: 0, through: 2700, by: 300)), .longGapsDaytimeTooLong(cutoff: 270 * 60)),
  ])
  func exposesFirstFailedLongGapCheck(
    starts: [Int], reason: FeedEstimate.Explanation.LearningReason
  ) throws {
    let result = estimate(starts)
    #expect(result.estimate == .around(minute(try #require(starts.last) + 180)))
    #expect(result.basis == .learning)
    #expect(result.explanation.learningReason == reason)
    #expect(try #require(result.explanation.overallMedian) > 270 * 60)
    #expect(result.explanation.longGapCutoff == 16200.0)
    #expect(result.explanation.gaps.isEmpty)
    #expect(result.explanation.bandMedian == nil)
    #expect(result.explanation.interval == nil)
  }

  /// `count` starts, evenly spread, whose last one is `days` after the first.
  private func spread(_ count: Int, days: Double) -> [Int] {
    (0..<count).map { Int((Double($0) * days * 1440 / Double(count - 1)).rounded()) }
  }

  @Test(arguments: [(0.5, 6), (1, 6), (2, 6), (2.5, 8), (3, 9)])
  func learnsOnlyWithThreeFeedsADay(days: Double, need: Int) {
    // A long fallback keeps the long-gap checks out of it.
    let preference = EstimatePreference.automatic(fallbackMinutes: 480)
    #expect(estimate(spread(need, days: days), preference: preference).basis == .learned)
    let short = estimate(spread(need - 1, days: days), preference: preference)
    #expect(short.basis == .learning)
    #expect(short.explanation.learningReason == .tooFewFeeds(count: need - 1, need: need))
  }

  @Test(arguments: [(1, 10), (2, 10), (2.5, 13), (3, 15)])
  func longGapsNeedFiveFeedsADay(days: Double, need: Int) {
    // Every spread here has gaps above this cutoff of 90 minutes.
    let preference = EstimatePreference.automatic(fallbackMinutes: 60)
    let enough = estimate(spread(need, days: days), preference: preference)
    #expect(enough.explanation.learningReason == .longGapsDaytimeTooLong(cutoff: 90 * 60))
    let short = estimate(spread(need - 1, days: days), preference: preference)
    #expect(short.explanation.learningReason == .longGapsTooFewFeeds(count: need - 1, need: need))
  }

  @Test func aPauseOf36HoursInACompleteLogKeepsLearning() {
    // Every 3 hours for 18 hours, nothing for 36, then every 3 hours again.
    let before = Array(stride(from: 0, through: 18 * 60, by: 180))
    let result = estimate(before + before.map { $0 + 54 * 60 })
    #expect(result.basis == .learned)
    #expect(result.explanation.countedStarts.count == 14)
    #expect(result.explanation.overallMedian == 180.0 * 60)
  }

  @Test func fixedUsesRawStartAndInactiveStatesHaveNoHistory() {
    let fixed = estimate([0, 15], preference: .fixed(150))
    #expect(fixed.estimate == .around(minute(165)))
    #expect(fixed.basis == .fixed)
    #expect(fixed.explanation.anchor == minute(15))
    #expect(fixed.explanation.fixedMinutes == 150)
    #expect(fixed.explanation.countedStarts.isEmpty)
    #expect(fixed.explanation.fallbackMinutes == nil)
    #expect(estimate([], preference: .fixed(150)).explanation.fixedMinutes == 150)
    for (result, state) in [
      (estimate([]), NextFeedEstimate.noFeed),
      (estimate([0], preference: .off), .off),
      (estimate([0], preference: .off, running: true), .running),
    ] {
      #expect(result.estimate == state)
      #expect(result.basis == nil)
      #expect(result.explanation == FeedEstimate.Explanation())
    }
  }
}
