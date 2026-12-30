import Foundation

public enum EstimatePreference: Codable, Equatable, Sendable {
  case off
  case automatic(fallbackMinutes: Int)
  case fixed(Int)

  public static func decode(interval: Int?, mode: String?, lastFixed: Int?) -> Self {
    guard let interval else { return .automatic(fallbackMinutes: 180) }
    guard interval > 0 else { return .off }
    guard mode == "automatic" else { return .fixed(interval) }
    return .automatic(fallbackMinutes: lastFixed.flatMap { $0 > 0 ? $0 : nil } ?? interval)
  }
}

public struct FeedEstimate: Equatable, Sendable {
  public typealias Explanation = FeedEstimateExplanation
  public static let windowHours = 72
  public static let minimumFeedCount = 6

  public enum Basis: Sendable { case learning, learned, fixed }
  public let estimate: NextFeedEstimate
  public let basis: Basis?
  public let explanation: Explanation

  init(estimate: NextFeedEstimate, basis: Basis? = nil, explanation: Explanation = Explanation()) {
    self.estimate = estimate
    self.basis = basis
    self.explanation = explanation
  }
}

extension Entry {
  fileprivate var feedStart: Date? {
    switch self {
    case .bottle(let start, _, _), .nursing(let start, .some, _): start
    default: nil
    }
  }
}

extension Summary {
  public func nextFeedStart(after now: Date) -> Date? {
    entries.lazy.compactMap(\.value.feedStart).filter { $0 > now }.min()
  }

  public func nextFeedEstimate(
    preference: EstimatePreference, now: Date, calendar: Calendar
  ) -> FeedEstimate {
    guard openNursing == nil else { return FeedEstimate(estimate: .running) }
    switch preference {
    case .off: return FeedEstimate(estimate: .off)
    case .fixed(let minutes):
      let estimate = nextFeedEstimate(intervalMinutes: minutes)
      var explanation = FeedEstimate.Explanation()
      explanation.fixedMinutes = minutes
      if case .around = estimate, let start = lastFeedStart {
        explanation.latestStart = start
        explanation.anchor = start
      }
      return FeedEstimate(
        estimate: estimate, basis: estimate == .noFeed ? nil : .fixed, explanation: explanation)
    case .automatic(let fallback):
      return automaticEstimate(
        entries: entries, fallbackMinutes: fallback, now: now, calendar: calendar)
    }
  }
}

/// Feeds that start less than 30 minutes after a group's first one count as one.
struct FeedGroup {
  let start: Date
  var count = 1

  static func all(_ starts: [Date]) -> [Self] {
    starts.sorted().reduce(into: []) { groups, start in
      if let last = groups.last, start.timeIntervalSince(last.start) < 1800 {
        groups[groups.count - 1].count += 1
      } else {
        groups.append(Self(start: start))
      }
    }
  }

  static func together(_ one: Date, _ other: Date, in starts: [Date]) -> Bool {
    let groups = all(starts)
    return groups.last { $0.start <= one }?.start == groups.last { $0.start <= other }?.start
  }
}

extension Summary {
  /// The automatic estimate once it is learned, and the smallest fallback setting that accepts it.
  func learnedEstimate(now: Date, calendar: Calendar) -> (date: Date, fromMinutes: Int)? {
    guard openNursing == nil, let evidence = automaticEvidence(entries: entries, now: now) else {
      return nil
    }
    func learned(_ minutes: Int) -> Date? {
      let result = explainAutomatic(evidence, fallbackMinutes: minutes, calendar: calendar)
      guard result.basis == .learned, case .around(let date) = result.estimate else { return nil }
      return date
    }
    var (low, high) = (1, FeedEstimate.windowHours * 60)
    guard let date = learned(high) else { return nil }
    // A longer setting accepts whatever a shorter one does.
    while low < high {
      let middle = (low + high) / 2
      if learned(middle) == nil { low = middle + 1 } else { high = middle }
    }
    return (date, low)
  }
}

private func automaticEstimate(
  entries: [TimelineEntry], fallbackMinutes: Int, now: Date, calendar: Calendar
) -> FeedEstimate {
  automaticEvidence(entries: entries, now: now).map {
    explainAutomatic($0, fallbackMinutes: fallbackMinutes, calendar: calendar)
  } ?? FeedEstimate(estimate: .noFeed)
}

private func automaticEvidence(
  entries: [TimelineEntry], now: Date
) -> FeedEstimate.Explanation? {
  let starts = entries.compactMap { entry -> (date: Date, id: UUID)? in
    guard let date = entry.value.feedStart, date <= now else { return nil }
    return (date, entry.id)
  }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }

  let groups = FeedGroup.all(starts.map(\.date))
  guard let anchor = groups.last?.start, let latest = starts.last else { return nil }

  // A group straddling the cutoff belongs to its first start.
  let window = groups.drop {
    anchor.timeIntervalSince($0.start) > TimeInterval(FeedEstimate.windowHours * 3600)
  }
  var explanation = FeedEstimate.Explanation()
  explanation.countedStarts = window.map(\.start)
  explanation.mergedStartCount = window.reduce(0) { $0 + $1.count - 1 }
  explanation.latestStart = latest.date
  explanation.anchor = anchor
  return explanation
}

extension FeedEstimate.Explanation {
  /// Fewer feeds than three a day hint at missed logs. Long gaps ask for five a day.
  fileprivate func neededFeeds(longGaps: Bool) -> Int {
    guard let first = countedStarts.first, let last = countedStarts.last else { return 0 }
    let days = last.timeIntervalSince(first) / 86400
    return longGaps
      ? max(10, Int((5 * days).rounded(.up)))
      : max(FeedEstimate.minimumFeedCount, Int((3 * days).rounded(.up)))
  }
}

private func explainAutomatic(
  _ evidence: FeedEstimate.Explanation, fallbackMinutes: Int, calendar: Calendar
) -> FeedEstimate {
  guard let anchor = evidence.anchor, let latest = evidence.latestStart else {
    return FeedEstimate(estimate: .noFeed)
  }
  var explanation = evidence
  let fallback = TimeInterval(fallbackMinutes) * 60
  let cutoff = 1.5 * fallback
  func learning(_ reason: FeedEstimate.Explanation.LearningReason) -> FeedEstimate {
    var evidence = explanation
    evidence.anchor = latest
    evidence.fallbackMinutes = fallbackMinutes
    if evidence.overallMedian != nil { evidence.longGapCutoff = cutoff }
    evidence.learningReason = reason
    return FeedEstimate(
      estimate: .around(latest + fallback), basis: .learning, explanation: evidence)
  }
  let count = evidence.countedStarts.count
  let need = evidence.neededFeeds(longGaps: false)
  guard count >= need else { return learning(.tooFewFeeds(count: count, need: need)) }

  let target = band(anchor, calendar: calendar)
  var gaps: [FeedEstimate.Explanation.Gap] = []
  var nonOvernight: [TimeInterval] = []
  var matching: [TimeInterval] = []
  for (start, end) in zip(explanation.countedStarts, explanation.countedStarts.dropFirst()) {
    let gap = end.timeIntervalSince(start)
    let startBand = band(start, calendar: calendar)
    gaps.append(.init(duration: gap, countsForBand: startBand == target))
    if startBand != .overnight { nonOvernight.append(gap) }
    if startBand == target { matching.append(gap) }
  }
  let overall = median(gaps.map(\.duration))
  explanation.overallMedian = overall
  if overall > cutoff {
    // Discount long nights only with five feeds a day and a daytime sample.
    let need = evidence.neededFeeds(longGaps: true)
    if count < need { return learning(.longGapsTooFewFeeds(count: count, need: need)) }
    if nonOvernight.count < 3 {
      return learning(.longGapsTooFewDaytimeGaps(count: nonOvernight.count, need: 3))
    }
    if median(nonOvernight) > cutoff { return learning(.longGapsDaytimeTooLong(cutoff: cutoff)) }
  }
  let bandMedian = matching.count >= 3 ? median(matching) : nil
  let interval = bandMedian.map { (overall + 2 * $0) / 3 } ?? overall
  explanation.gaps = gaps
  explanation.band = target
  explanation.bandGapCount = matching.count
  explanation.bandMedian = bandMedian
  explanation.interval = interval
  return FeedEstimate(
    estimate: .around(anchor.addingTimeInterval(interval)), basis: .learned,
    explanation: explanation)
}

private func band(_ date: Date, calendar: Calendar) -> FeedEstimate.Explanation.Band {
  switch calendar.component(.hour, from: date) {
  case 6..<17: .day
  case 17..<21: .evening
  default: .overnight
  }
}

private func median(_ gaps: [TimeInterval]) -> TimeInterval {
  let sorted = gaps.sorted()
  return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
}
