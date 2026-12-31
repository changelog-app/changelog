import Foundation
import Testing

struct EveryHourTests {
  @Test(arguments: [
    ("GMT", "2026-12-15T14:37:20Z", ["14:00", "15:00", "16:00"]),
    ("Asia/Kolkata", "2026-12-15T14:37:20Z", ["20:00", "21:00", "22:00"]),
    // Clocks go forward: 1:59 is followed by 3:00.
    ("America/Los_Angeles", "2026-03-08T09:37:20Z", ["01:00", "03:00", "04:00"]),
    // Clocks go back: 1:00 comes twice.
    ("America/Los_Angeles", "2026-11-01T08:37:20Z", ["01:00", "01:00", "02:00"]),
  ])
  func ticksOnFullLocalHoursOnly(zone: String, opened: String, ticks: [String]) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let start = try Date(opened, strategy: .iso8601)
    let dates = Array(EveryHour(calendar: calendar).entries(from: start, mode: .normal).prefix(3))
    let shown = dates.map { date in
      let time = calendar.dateComponents([.hour, .minute, .second], from: date)
      return String(format: "%02d:%02d", time.hour ?? -1, time.minute ?? -1)
    }
    #expect(shown == ticks)
    #expect(dates[0] <= start)
    #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 3600 })
  }
}
