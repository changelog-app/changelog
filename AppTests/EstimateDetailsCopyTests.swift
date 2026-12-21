import Core
import Foundation
import Testing

struct EstimateDetailsCopyTests {
  @Test(arguments: [
    ("2026-12-15T18:00:00-08:00", "2026-12-15T20:30:00-08:00"),
    ("2026-12-15T23:30:00-08:00", "2026-12-16T02:00:00-08:00"),
    ("2026-03-07T23:30:00-08:00", "2026-03-08T03:00:00-07:00"),
  ])
  func estimateTimeOmitsDate(start: String, expected: String) throws {
    let start = try Date(start, strategy: .iso8601)
    let expected = try Date(expected, strategy: .iso8601)
    let timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let now = start.addingTimeInterval(600)
    let summary = Summary(events: [CareEvent(date: start, kind: .bottle(amount: nil))])
    let result = summary.nextFeedEstimate(preference: .fixed(150), now: now, calendar: calendar)
    let copy = EstimateDetailsCopy(
      result: result, now: now, calendar: calendar, timeZone: timeZone, fallbackSource: .unknown)

    var timeOnly = Date.FormatStyle(date: .omitted, time: .shortened)
    timeOnly.calendar = calendar
    timeOnly.timeZone = timeZone
    #expect(result.estimate == .around(expected))
    #expect(copy.estimatedTime == expected.formatted(timeOnly))
  }
}
