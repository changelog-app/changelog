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

  public struct AxisCandidate: Sendable {
    public let date: Date
    public let centerX: Double
    public let width: Double

    public init(date: Date, centerX: Double, width: Double) {
      self.date = date
      self.centerX = centerX
      self.width = width
    }
  }

  public enum AxisLabelKind: Hashable, Sendable {
    case now
    case hour(Date)
  }

  public struct AxisLabel: Sendable {
    public let kind: AxisLabelKind
    public let minX: Double
    public let maxX: Double
    public var centerX: Double { (minX + maxX) / 2 }
  }

  public func axisLabelHours(calendar: Calendar, folded: Bool) -> [Date] {
    clockHours(calendar: calendar).filter { date in
      let hour = calendar.component(.hour, from: date)
      return folded ? hour == 6 || hour == 18 : hour.isMultiple(of: 6)
    }
  }

  /// Place "now" first within its half-open window, then hours in time order.
  public func axisLabels(
    candidates: [AxisCandidate], now: AxisCandidate?, width: Double, gap: Double
  ) -> [AxisLabel] {
    func frame(_ label: AxisCandidate, kind: AxisLabelKind) -> AxisLabel {
      let left =
        label.width > width
        ? (width - label.width) / 2
        : min(max(0, label.centerX - label.width / 2), width - label.width)
      return AxisLabel(kind: kind, minX: left, maxX: left + label.width)
    }
    var placed: [AxisLabel] = []
    if let now, window.contains(now.date) {
      placed.append(frame(now, kind: .now))
    }
    for hour in candidates.sorted(by: { $0.date < $1.date }) where hour.width <= width {
      let label = frame(hour, kind: .hour(hour.date))
      if placed.allSatisfy({
        label.minX >= $0.maxX + gap || $0.minX >= label.maxX + gap
      }) {
        placed.append(label)
      }
    }
    return placed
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
