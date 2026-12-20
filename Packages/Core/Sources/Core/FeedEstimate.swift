import Foundation

public enum EstimatePreference: Equatable, Sendable {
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
  public enum Basis: Sendable { case learning, learned, fixed }
  public let estimate: NextFeedEstimate
  public let basis: Basis?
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
    guard openNursing == nil else { return FeedEstimate(estimate: .running, basis: nil) }
    switch preference {
    case .off: return FeedEstimate(estimate: .off, basis: nil)
    case .fixed(let minutes):
      let estimate = nextFeedEstimate(intervalMinutes: minutes)
      return FeedEstimate(estimate: estimate, basis: estimate == .noFeed ? nil : .fixed)
    case .automatic(let fallback):
      return automaticEstimate(
        entries: entries, fallbackMinutes: fallback, now: now, calendar: calendar)
    }
  }
}

private func automaticEstimate(
  entries: [TimelineEntry], fallbackMinutes: Int, now: Date, calendar: Calendar
) -> FeedEstimate {
  let starts = entries.compactMap { entry -> (date: Date, id: UUID)? in
    guard let date = entry.value.feedStart, date <= now else { return nil }
    return (date, entry.id)
  }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }

  var groups: [Date] = []
  for start in starts {
    if let first = groups.last, start.date.timeIntervalSince(first) < 1800 { continue }
    groups.append(start.date)
  }
  guard let anchor = groups.last, let latest = starts.last else {
    return FeedEstimate(estimate: .noFeed, basis: nil)
  }

  // A group straddling the cutoff belongs to its first start.
  let window = groups.drop { anchor.timeIntervalSince($0) > 48 * 3600 }
  let fallback = TimeInterval(fallbackMinutes) * 60
  let learning = FeedEstimate(estimate: .around(latest.date + fallback), basis: .learning)
  guard window.count >= 6 else { return learning }

  enum Band { case day, evening, overnight }
  func band(_ date: Date) -> Band {
    switch calendar.component(.hour, from: date) {
    case 6..<17: .day
    case 17..<21: .evening
    default: .overnight
    }
  }

  func median(_ gaps: [TimeInterval]) -> TimeInterval {
    let sorted = gaps.sorted()
    return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
  }

  let target = band(anchor)
  var gaps: [TimeInterval] = []
  var nonOvernight: [TimeInterval] = []
  var matching: [TimeInterval] = []
  for (start, end) in zip(window, window.dropFirst()) {
    let gap = end.timeIntervalSince(start)
    gaps.append(gap)
    let startBand = band(start)
    if startBand != .overnight { nonOvernight.append(gap) }
    if startBand == target { matching.append(gap) }
  }
  let overall = median(gaps)
  let cutoff = 1.5 * fallback
  if overall > cutoff {
    // Discount long nights only with two days' worth of five feeds and a daytime sample.
    guard window.count >= 10, nonOvernight.count >= 3, median(nonOvernight) <= cutoff else {
      return learning
    }
  }
  let interval = matching.count >= 3 ? (overall + 2 * median(matching)) / 3 : overall
  return FeedEstimate(estimate: .around(anchor.addingTimeInterval(interval)), basis: .learned)
}
