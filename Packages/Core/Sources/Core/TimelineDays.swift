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
