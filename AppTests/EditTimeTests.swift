import SwiftUI
import Testing
import UIKit

struct EditTimeTests {
  private let english = Locale(identifier: "en_US")
  private let german = Locale(identifier: "de_DE")

  private func calendar(_ zone: String = "America/New_York") throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    return calendar
  }

  /// Local time in the calendar's zone, like "2026-12-31 23:59".
  private func date(_ text: String, in calendar: Calendar) throws -> Date {
    let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
      .year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)
    return try Date("\(text):00", strategy: style)
  }

  @Test func namesTodayAndYesterdayByCalendarDay() throws {
    let calendar = try calendar()
    let now = try date("2027-01-01 00:01", in: calendar)
    let late = try date("2026-12-31 23:59", in: calendar)
    for spoken in [false, true] {
      func day(_ date: Date, at now: Date, _ locale: Locale) -> String {
        GrowthTime.day(of: date, at: now, calendar: calendar, locale: locale, spoken: spoken)
      }
      #expect(day(now, at: now, english) == "Today")
      #expect(day(now, at: now, german) == "Heute")
      #expect(day(late, at: now, english) == "Yesterday")
      #expect(day(late, at: now, german) == "Gestern")
      // The drawer stays open over midnight.
      #expect(day(late, at: late, english) == "Today")
    }
  }

  @Test func otherDaysHaveAWeekdayAndNoYear() throws {
    let calendar = try calendar()
    let now = try date("2027-01-02 12:00", in: calendar)
    func day(_ date: Date, _ locale: Locale, spoken: Bool = false) -> String {
      GrowthTime.day(of: date, at: now, calendar: calendar, locale: locale, spoken: spoken)
    }
    let twoDaysAgo = try date("2026-12-31 21:06", in: calendar)
    #expect(day(twoDaysAgo, english) == "Thu, Dec 31")
    #expect(day(twoDaysAgo, german) == "Do. 31. Dez.")
    #expect(day(twoDaysAgo, english, spoken: true) == "Thursday, December 31")
    #expect(day(twoDaysAgo, german, spoken: true) == "Donnerstag, 31. Dezember")
    let overAYearAgo = try date("2025-12-10 09:00", in: calendar)
    #expect(day(overAYearAgo, english) == "Wed, Dec 10")
    #expect(day(overAYearAgo, english, spoken: true) == "Wednesday, December 10")
    let tomorrow = try date("2027-01-03 00:05", in: calendar)
    #expect(day(tomorrow, english) == "Sun, Jan 3")
  }

  @Test func steppingOverMidnightChangesTheDay() throws {
    let calendar = try calendar()
    let now = try date("2026-12-15 00:30", in: calendar)
    func day(_ time: GrowthTime) -> String {
      GrowthTime.day(of: time.date(at: now), at: now, calendar: calendar, locale: english)
    }
    let start = GrowthTime.fixed(try date("2026-12-15 00:02", in: calendar))
    let earlier = start.stepped(earlier: true, at: now)
    #expect([day(start), day(earlier)] == ["Today", "Yesterday"])
    #expect(day(earlier.stepped(earlier: false, at: now)) == "Today")
  }

  /// Havana's clocks go from midnight to 1 AM on March 8: that day has 23 hours and no 12:30 AM.
  @Test func aShortDayIsStillADay() throws {
    let calendar = try calendar("America/Havana")
    let now = try date("2026-03-09 00:30", in: calendar)
    let saturday = try date("2026-03-07 23:59", in: calendar)
    let sunday = try date("2026-03-08 01:00", in: calendar)
    #expect(now.timeIntervalSince(saturday) < 86_400)
    func day(_ date: Date, at now: Date) -> String {
      GrowthTime.day(of: date, at: now, calendar: calendar, locale: english)
    }
    #expect(day(sunday, at: now) == "Yesterday")
    #expect(day(saturday, at: now) == "Sat, Mar 7")
    #expect(day(saturday, at: sunday) == "Yesterday")
  }

  @MainActor
  @Test(arguments: ["11:55 PM", "23:55"])
  func largestNormalTextFitsBetweenTheButtons(clock: String) {
    typealias Size = Pebble.Size.LogTimeStepper
    let points = UIFontMetrics(forTextStyle: .title1).scaledValue(
      for: Size.value,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge))
    let text = Text(clock).font(.system(size: points, weight: .bold, design: .rounded))
      .monospacedDigit()
    let width = UIHostingController(rootView: text)
      .sizeThatFits(in: CGSize(width: 1_000, height: 100)).width
    let spacing: CGFloat = 6
    let room = 375 - 2 * (Pebble.Spacing.readingInset + Size.padding + Size.button + spacing)
    #expect(points > Size.value)
    #expect(width <= room, "\(width) in \(room)")
  }
}
