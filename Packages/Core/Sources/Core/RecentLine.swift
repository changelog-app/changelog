import Foundation

/// The last six hours up to and including `now`, for the line on the first screen.
public struct RecentLine: Sendable {
  public static let duration: TimeInterval = 6 * 3600
  private static let quarter: TimeInterval = 900

  public let now: Date
  public let model: DayLineModel
  /// Clamped to the left edge when the feed began before the window. Such a feed has no mark.
  public let runningStart: Date?
  private let entries: [TimelineEntry]

  /// `entries` in the order of `Timeline`: running ones, then newest first.
  public init(entries: [TimelineEntry], running: UUID?, now: Date) {
    let start = now.addingTimeInterval(-Self.duration)
    let end = Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.nextUp)
    let window = start..<end
    let recent = entries.prefix { $0.value.isRunning || $0.value.date >= start }
    let feed = recent.first { $0.id == running }.map(\.value.date).flatMap { $0 <= now ? $0 : nil }
    self.now = now
    runningStart = feed.map { max($0, start) }
    self.entries = recent.filter {
      window.contains($0.value.date) || (feed != nil && $0.id == running)
    }
    model = DayLineModel(
      window: window, entries: Array(recent), runningIDs: Set([running].compactMap(\.self)))
  }

  /// Moves each quarter hour, and at once when the log changes or the app comes back.
  public static func clock(tick: Date, changed: Date) -> Date {
    let seconds = tick.timeIntervalSinceReferenceDate
    let last = Date(timeIntervalSinceReferenceDate: (seconds / quarter).rounded(.down) * quarter)
    return max(last, changed)
  }

  /// Every full local hour, the window's first instant included. Steps through quarter hours:
  /// all time zones and clock changes are multiples of one.
  public func hours(calendar: Calendar) -> [Date] {
    let start = model.window.lowerBound.timeIntervalSinceReferenceDate
    let first = (start / Self.quarter).rounded(.up) * Self.quarter
    return stride(from: first, through: now.timeIntervalSinceReferenceDate, by: Self.quarter)
      .map(Date.init(timeIntervalSinceReferenceDate:))
      .filter { calendar.component(.minute, from: $0) == 0 }
  }

  /// Odd clock hours keep their marks as the line moves on; every second mark would jump each hour.
  public func labelHours(calendar: Calendar) -> [Date] {
    hours(calendar: calendar).filter {
      !calendar.component(.hour, from: $0).isMultiple(of: 2)
    }
  }

  /// "now" stays inside the line. An hour that would touch another label or pass an edge is left
  /// out, never shifted.
  public func axisLabels(
    candidates: [DayLineModel.AxisCandidate], now: DayLineModel.AxisCandidate, width: Double,
    gap: Double
  ) -> [DayLineModel.AxisLabel] {
    let inside = candidates.filter {
      $0.centerX - $0.width / 2 >= 0 && $0.centerX + $0.width / 2 <= width
    }
    return model.axisLabels(candidates: inside, now: now, width: width, gap: gap)
  }

  /// One sentence. Counts entries, not stacks; a feed still running counts as one.
  public var spoken: String {
    var feeds = 0
    var pumps = 0
    var diapers = 0
    for entry in entries {
      switch entry.value {
      case .bottle, .nursing: feeds += 1
      case .pump, .pumping: pumps += 1
      case .diaper: diapers += 1
      case .growth, .note: break
      }
    }
    let kinds = [(feeds, "feed"), (pumps, "pump"), (diapers, "diaper")].filter { $0.0 > 0 }
    guard let last = kinds.last else {
      return "No feeds, pumps or diapers logged in the last six hours."
    }
    let parts = kinds.map { "\(Self.words($0.0)) \($0.1)\($0.0 == 1 ? "" : "s")" }
    let list =
      parts.count == 1
      ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    let verb = parts.count == 1 && last.0 == 1 ? "was" : "were"
    return "In the last six hours, \(list) \(verb) logged."
  }

  private static func words(_ count: Int) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en")
    formatter.numberStyle = .spellOut
    return formatter.string(from: count as NSNumber) ?? "\(count)"
  }
}
