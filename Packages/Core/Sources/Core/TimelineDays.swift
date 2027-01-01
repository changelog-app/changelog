import Foundation

public struct TimelineDay: Identifiable, Sendable {
  public let window: Range<Date>
  public let isTonight: Bool
  public let isCurrent: Bool
  public let rows: [TimelineEntry]
  public let marks: [TimelineEntry]

  public var id: Date { window.lowerBound }

  public func summary(runningIDs: Set<UUID>) -> String {
    var feeds = 0
    var pumps = 0
    var diapers = 0
    for row in rows {
      switch row.value {
      case .bottle, .nursing: feeds += 1
      case .pump, .pumping: pumps += 1
      case .diaper: diapers += 1
      case .growth, .note: break
      }
    }
    let running = isCurrent ? rows.count(where: { runningIDs.contains($0.id) }) : 0
    let progress = running == 0 ? "" : ", \(running) in progress"
    let pumpCount = pumps == 0 ? "" : "\(pumps) \(pumps == 1 ? "pump" : "pumps"), "
    return "\(feeds) \(feeds == 1 ? "feed" : "feeds"), "
      + pumpCount + "\(diapers) \(diapers == 1 ? "diaper" : "diapers")\(progress)."
  }
}

/// The days a list has loaded: from the start of one day on. Grows into the past while someone scrolls.
public struct TimelineWindow: Equatable, Sendable {
  private static let days = 14
  public private(set) var start: Date

  public init(now: Date, calendar: Calendar) {
    start = Self.start(endingAt: now, calendar: calendar)
  }

  /// What a list shows and sorts.
  public struct Loaded: Sendable {
    public let entries: [TimelineEntry]
    /// The newest entry of the days not loaded yet.
    public let older: TimelineEntry?
    let readCount: Int
  }

  /// `entries` in the order of `Timeline`: running ones, then newest first. Reads no further than
  /// the first finished entry before the window.
  public func loaded(from entries: [TimelineEntry]) -> Loaded {
    guard
      let end = entries.firstIndex(where: { !$0.value.isRunning && $0.value.date < start })
    else { return Loaded(entries: entries, older: nil, readCount: entries.count) }
    return Loaded(
      entries: entries[..<end].filter { $0.value.date >= start }, older: entries[end],
      readCount: end + 1)
  }

  /// Adds the 14 days that end with `older`, so gaps in the log are skipped.
  public mutating func add(_ older: TimelineEntry, calendar: Calendar) {
    start = min(start, Self.start(endingAt: older.value.date, calendar: calendar))
  }

  /// Adds days up to the one of `entry`.
  public mutating func reach(_ entry: TimelineEntry, calendar: Calendar) {
    start = min(start, calendar.startOfDay(for: entry.value.date))
  }

  /// Only the newest days again. Each new entry compares all loaded days.
  public mutating func letGo(now: Date, calendar: Calendar) {
    start = max(start, Self.start(endingAt: now, calendar: calendar))
  }

  /// After a quiet fortnight the last finished entries are loaded at once.
  public func filled(from entries: [TimelineEntry], calendar: Calendar) -> Self {
    let loaded = loaded(from: entries)
    guard let older = loaded.older, loaded.entries.allSatisfy(\.value.isRunning) else {
      return self
    }
    var window = self
    window.add(older, calendar: calendar)
    return window
  }

  private static func start(endingAt date: Date, calendar: Calendar) -> Date {
    let day = calendar.startOfDay(for: date)
    return calendar.date(byAdding: .day, value: 1 - days, to: day) ?? day
  }
}

/// The clock hour of Today's list. Days, Tonight and part-of-day bands change only on a full hour.
public struct TimelineHour: Equatable, Sendable {
  public let start: Date
  public let end: Date

  public init(containing now: Date, calendar: Calendar) {
    let hour =
      calendar.dateInterval(of: .hour, for: now) ?? DateInterval(start: now, duration: 3600)
    (start, end) = (hour.start, hour.end)
  }
}

public enum TimelineDays {
  public static func group(
    _ entries: [TimelineEntry], now: Date, calendar: Calendar
  ) -> [TimelineDay] {
    guard !entries.isEmpty, let today = calendar.dateInterval(of: .day, for: now) else {
      return []
    }
    let hour = calendar.component(.hour, from: now)
    let night = (hour >= 20 || hour < 6) ? nightWindow(now: now, calendar: calendar) : nil
    let byDay = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.value.date) }
    var days: [TimelineDay] = []
    if let night {
      let rows =
        ([night.lowerBound, night.upperBound].flatMap {
          byDay[calendar.startOfDay(for: $0)] ?? []
        }).filter { night.contains($0.value.date) }.sorted { $0.value.date > $1.value.date }
      days.append(
        TimelineDay(window: night, isTonight: true, isCurrent: true, rows: rows, marks: rows))
    }
    var dates = Set(byDay.keys)
    if night == nil { dates.insert(today.start) }
    for date in dates.sorted(by: >) {
      guard let day = calendar.dateInterval(of: .day, for: date) else { continue }
      let marks = byDay[date] ?? []
      let rows = marks.filter { night?.contains($0.value.date) != true }
      let current = night == nil && date == today.start
      if current || !rows.isEmpty {
        days.append(
          TimelineDay(
            window: day.start..<day.end, isTonight: false, isCurrent: current,
            rows: rows, marks: marks))
      }
    }
    return days
  }

  private static func nightWindow(now: Date, calendar: Calendar) -> Range<Date>? {
    let early = calendar.component(.hour, from: now) < 6
    let today = calendar.startOfDay(for: now)
    guard
      let evening = calendar.date(byAdding: .day, value: early ? -1 : 0, to: today),
      let morning = calendar.date(byAdding: .day, value: 1, to: evening),
      let start = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: evening),
      let end = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: morning)
    else { return nil }
    return start..<end
  }
}
