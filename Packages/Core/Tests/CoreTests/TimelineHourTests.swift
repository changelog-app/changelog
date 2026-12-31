import Foundation
import Testing

@testable import Core

struct TimelineHourTests {
  /// Today's list knows only the hour, so that a minute's tick changes nothing in it.
  @Test(arguments: [
    ("UTC", 12, 14), ("Asia/Kolkata", 12, 14), ("America/Los_Angeles", 3, 7),
    ("America/Los_Angeles", 10, 31), ("Australia/Lord_Howe", 10, 3), ("Australia/Lord_Howe", 4, 4),
  ])
  func theHourGroupsLikeEachOfItsMinutes(zone: String, month: Int, day: Int) throws {
    var local = Calendar(identifier: .gregorian)
    local.timeZone = try #require(TimeZone(identifier: zone))
    let start = try #require(
      local.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
    let entries = (0..<60).map {
      TimelineEntry(
        id: UUID(), value: .bottle(date: start + Double(48 - $0) * 3000, amount: nil))
    }
    func shown(_ now: Date) -> [String] {
      TimelineDays.group(entries, now: now, calendar: local).flatMap { day in
        ["\(day.window) \(day.isTonight) \(day.isCurrent) \(day.marks.map(\.id))"]
          + TimelineSections.group(day.rows, now: now, calendar: local).map {
            "\($0.title) \($0.entries.map(\.id))"
          }
      }
    }
    var hours: [TimelineHour] = []
    for minute in 0..<(36 * 60) {
      let now = start + Double(minute) * 60 + 59
      let hour = TimelineHour(containing: now, calendar: local)
      #expect(hour.start <= now && now < hour.end)
      if hours.last != hour {
        hours.append(hour)
        #expect(shown(hour.start) == shown(hour.end - 1))
      }
      if minute.isMultiple(of: 25) { #expect(shown(now) == shown(hour.start)) }
    }
    #expect(hours.count <= 37)
  }
}
