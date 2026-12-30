import Foundation

/// What an estimate says as its time comes and goes without a new feed.
public enum EstimateStage: Equatable, Sendable {
  case upcoming
  case now
  /// Half a gap past the estimate. `since` is the latest feed start.
  case noFeed(since: Date)

  /// People see whole minutes, so an estimate is reached at the start of its minute.
  public static func hasPassed(_ estimate: Date, now: Date) -> Bool {
    now.timeIntervalSinceReferenceDate >= minute(of: estimate)
  }

  public static func minute(of date: Date) -> TimeInterval {
    (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
  }
}

extension FeedEstimate {
  public func stage(now: Date) -> EstimateStage {
    guard case .around(let date) = estimate, EstimateStage.hasPassed(date, now: now) else {
      return .upcoming
    }
    guard let gap = explanation.gap, let latest = explanation.latestStart else { return .now }
    // The first whole minute at or past half a gap. A learned gap can carry float noise.
    let half = date.timeIntervalSinceReferenceDate + gap / 2 - 0.001
    let boundary = (half / 60).rounded(.up) * 60
    return now.timeIntervalSinceReferenceDate >= boundary ? .noFeed(since: latest) : .now
  }
}

/// Where a day line shows the estimate.
public enum EstimateMarker: Equatable, Sendable {
  case time(Date)
  /// A ring around the now dot: the estimate's time has passed.
  case now
}

extension DayLineModel {
  public func estimateMarker(
    _ estimate: NextFeedEstimate, isCurrent: Bool, now: Date
  ) -> EstimateMarker? {
    if isCurrent, case .around(let date) = estimate, EstimateStage.hasPassed(date, now: now) {
      return .now
    }
    return self.estimate(estimate, isCurrent: isCurrent).map(EstimateMarker.time)
  }
}

extension WidgetSnapshot {
  public func estimateMarker(now: Date) -> EstimateMarker? {
    guard let nextFeedAround, runningFeedStart == nil else { return nil }
    if EstimateStage.hasPassed(nextFeedAround, now: now) { return .now }
    return DayLineWindow(now: now).showsEstimate(nextFeedAround, running: nil)
      ? .time(nextFeedAround) : nil
  }
}
