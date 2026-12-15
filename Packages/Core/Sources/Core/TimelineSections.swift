import Foundation

public struct TimelineSection: Identifiable, Sendable {
  public struct SectionID: Hashable, Sendable {
    let day: Date
    let period: String
  }

  public let id: SectionID
  public let title: String
  public fileprivate(set) var entries: [TimelineEntry]
}

public enum TimelineSections {
  public static func group(
    _ entries: [TimelineEntry], now: Date, calendar: Calendar
  ) -> [TimelineSection] {
    let today = calendar.startOfDay(for: now)
    var sections: [TimelineSection] = []
    for entry in entries {
      let date = entry.value.date
      let period =
        switch calendar.component(.hour, from: date) {
        case 0..<5: "AFTER MIDNIGHT"
        case 5..<12: "MORNING"
        case 12..<17: "AFTERNOON"
        default: "EVENING"
        }
      let day = calendar.startOfDay(for: date)
      let id = TimelineSection.SectionID(day: day, period: period)
      if sections.last?.id == id {
        sections[sections.count - 1].entries.append(entry)
      } else {
        let weekday = calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
        let title = day == today ? period : "\(weekday.uppercased()) \(period)"
        sections.append(TimelineSection(id: id, title: title, entries: [entry]))
      }
    }
    return sections
  }
}
