import Foundation

public enum LogTimeSelection: Equatable, Sendable {
  case offset(LogTimeOffset)
  case clock(Date)

  public static let now = Self.offset(LogTimeOffset())

  public func date(at now: Date) -> Date {
    switch self {
    case .offset(let offset): offset.date(at: now)
    case .clock(let date): date
    }
  }

  public func offset(at now: Date) -> LogTimeOffset {
    if case .offset(let offset) = self { return offset }
    let minutes = max(
      0,
      min(
        Double(LogTimeOffset.maximumMinutes),
        now.timeIntervalSince(date(at: now)) / 60))
    return LogTimeOffset(minutes: Int(minutes))
  }

  public static func range(at now: Date) -> ClosedRange<Date> {
    LogTimeOffset(minutes: LogTimeOffset.maximumMinutes).date(at: now)...now
  }

  /// Limit an earlier wheel pick to the last minute reachable without crossing a session. A time that doesn't fit
  /// itself limits nothing: any pick may be the way out.
  public func choosingClockTime<Limit>(
    _ choice: Date, at now: Date, issue: (Date, Date?) -> Limit?
  ) -> (selection: Self, limit: Limit?) {
    let range = Self.range(at: now)
    let target = min(range.upperBound, max(range.lowerBound, choice))
    let current = date(at: now)
    let through = target < current ? current : nil
    guard let limit = issue(target, through), issue(current, nil) == nil else {
      return (.clock(target), nil)
    }
    guard target < current, range.contains(current) else { return (self, limit) }
    let distance = Int(current.timeIntervalSince(target) / 60)
    var valid = 0
    var invalid = distance + 1
    while invalid - valid > 1 {
      let midpoint = valid + (invalid - valid) / 2
      let candidate = target.addingTimeInterval(Double(distance - midpoint) * 60)
      if issue(candidate, current) == nil { valid = midpoint } else { invalid = midpoint }
    }
    guard valid > 0 else { return (self, limit) }
    let clamped = target.addingTimeInterval(Double(distance - valid) * 60)
    return (.clock(clamped), limit)
  }
}
