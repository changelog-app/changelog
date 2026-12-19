import Foundation

public struct DayLineModel: Sendable {
  public enum Lane: Sendable { case feed, diaper }

  public struct Mark: Identifiable, Sendable {
    public let entry: TimelineEntry
    public let lane: Lane
    public let isRunning: Bool
    public let position: Double
    public let count: Int
    public var id: UUID { entry.id }
  }

  public let window: Range<Date>
  private let entries: [TimelineEntry]
  private let runningIDs: Set<UUID>

  public init(window: Range<Date>, entries: [TimelineEntry], runningIDs: Set<UUID>) {
    self.window = window
    self.entries = entries.filter { window.contains($0.value.date) }
    self.runningIDs = runningIDs
  }

  public var lastFeed: Date? {
    entries.compactMap { entry in
      switch entry.value {
      case .bottle, .nursing(_, .some, _): entry.value.date
      default: nil
      }
    }.max()
  }

  public func estimate(_ estimate: NextFeedEstimate, isCurrent: Bool) -> Date? {
    guard isCurrent, case .around(let date) = estimate, window.contains(date) else { return nil }
    return date
  }

  public func fraction(at date: Date) -> Double {
    date.timeIntervalSince(window.lowerBound)
      / window.upperBound.timeIntervalSince(window.lowerBound)
  }

  public func clockHours(calendar: Calendar) -> [Date] {
    func next(after date: Date) -> Date? {
      calendar.nextDate(
        after: date, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .strict)
    }
    guard let first = next(after: window.lowerBound) else { return [] }
    return Array(sequence(first: first, next: next).prefix(while: { $0 < window.upperBound }))
  }

  /// Place measured labels in priority order, with "now" first when present.
  /// Each result is a horizontal frame, or nil if the label would crowd an earlier one.
  public static func axisLabelFrames(
    _ labels: [(x: Double, width: Double)], width: Double
  ) -> [Range<Double>?] {
    var placed: [Range<Double>] = []
    return labels.map { label in
      let left =
        label.width > width
        ? (width - label.width) / 2
        : min(max(0, label.x - label.width / 2), width - label.width)
      let frame = left..<(left + label.width)
      guard
        placed.allSatisfy({
          frame.lowerBound >= $0.upperBound + 4 || $0.lowerBound >= frame.upperBound + 4
        })
      else { return nil }
      placed.append(frame)
      return frame
    }
  }

  public func marks(width: Double, feedChip: Double, diaperChip: Double) -> [Mark] {
    let sorted = entries.sorted { $0.value.date < $1.value.date }
    return [.feed, .diaper].flatMap { (lane: Lane) -> [Mark] in
      let threshold = 0.9 * (lane == .feed ? feedChip : diaperChip)
      var result: [Mark] = []
      var priorX: Double?
      for entry in sorted where Self.lane(for: entry.value) == lane {
        let position = fraction(at: entry.value.date) * width
        let running = runningIDs.contains(entry.id)
        let isNear = priorX.map { position - $0 < threshold } ?? false
        if let previous = result.last, !running, !previous.isRunning, isNear {
          let count = previous.count + 1
          let mean = previous.position + (position - previous.position) / Double(count)
          result[result.count - 1] = Mark(
            entry: entry, lane: lane, isRunning: false, position: mean, count: count)
        } else {
          result.append(
            Mark(entry: entry, lane: lane, isRunning: running, position: position, count: 1))
        }
        priorX = position
      }
      return result
    }
  }

  public static func hit(_ marks: [Mark], x position: Double, lane: Lane, slop: Double) -> Mark? {
    marks.filter { $0.lane == lane && abs($0.position - position) <= slop }
      .min { abs($0.position - position) < abs($1.position - position) }
  }

  private static func lane(for entry: Entry) -> Lane? {
    switch entry {
    case .bottle, .nursing, .pump, .pumping: .feed
    case .diaper: .diaper
    case .note, .growth: nil
    }
  }
}
