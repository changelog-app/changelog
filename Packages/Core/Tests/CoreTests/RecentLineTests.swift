import Foundation
import Testing

@testable import Core

struct RecentLineTests {
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_100)

  private func bottle(_ date: Date) -> TimelineEntry {
    TimelineEntry(id: UUID(), value: .bottle(date: date, amount: nil))
  }

  private func calendar(_ zone: String) throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    return calendar
  }

  private func date(
    _ calendar: Calendar, _ day: Int, _ hour: Int, _ minute: Int = 0
  ) throws -> Date {
    try #require(
      calendar.date(
        from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)))
  }

  private func clock(_ dates: [Date], _ calendar: Calendar) -> [Int] {
    dates.map { calendar.component(.hour, from: $0) }
  }

  @Test func windowHoldsBothEnds() {
    let entries = [bottle(now), bottle(now - 21_600), bottle(now - 21_601)]
    let line = RecentLine(entries: entries, running: nil, now: now)
    let shown = line.model.marks(width: 330, feedChip: 36, diaperChip: 32)
    #expect(Set(shown.map(\.id)) == Set(entries.prefix(2).map(\.id)))
    #expect(line.model.fraction(at: now - 21_600) == 0)
    #expect(line.spoken == "In the last six hours, two feeds were logged.")
  }

  @Test func marksFullHoursAndLabelsOddOnes() throws {
    let york = try calendar("America/New_York")
    let midnight = RecentLine(entries: [], running: nil, now: try date(york, 11, 0, 15))
    #expect(clock(midnight.hours(calendar: york), york) == [19, 20, 21, 22, 23, 0])
    #expect(clock(midnight.labelHours(calendar: york), york) == [19, 21, 23])

    let afternoon = RecentLine(entries: [], running: nil, now: try date(york, 11, 15))
    #expect(clock(afternoon.hours(calendar: york), york) == [9, 10, 11, 12, 13, 14, 15])
    #expect(clock(afternoon.labelHours(calendar: york), york) == [9, 11, 13, 15])

    // Clocks go back at 2 AM on November 1: 1 AM comes twice.
    let change = RecentLine(entries: [], running: nil, now: try date(york, 1, 4))
    #expect(clock(change.hours(calendar: york), york) == [23, 0, 1, 1, 2, 3, 4])
  }

  @Test(arguments: ["Asia/Kolkata", "Asia/Kathmandu"])
  func marksLocalHoursOffTheFullHour(zone: String) throws {
    let local = try calendar(zone)
    let line = RecentLine(entries: [], running: nil, now: try date(local, 11, 15, 15))
    let hours = line.hours(calendar: local)
    #expect(clock(hours, local) == [10, 11, 12, 13, 14, 15])
    #expect(hours.allSatisfy { local.component(.minute, from: $0) == 0 })
    #expect(clock(line.labelHours(calendar: local), local) == [11, 13, 15])
  }

  @Test func labelsAreLeftOutNotShifted() {
    let line = RecentLine(entries: [], running: nil, now: now)
    let hours = [10.0, 100, 200, 285].enumerated().map { index, center in
      DayLineModel.AxisCandidate(date: now + Double(index), centerX: center, width: 40)
    }
    let labels = line.axisLabels(
      candidates: hours, now: .init(date: now, centerX: 310, width: 30), width: 330, gap: 4)
    #expect(labels.map(\.centerX) == [310, 100, 200])
    #expect(labels.first?.kind == .now)
  }

  @Test func olderRunningFeedIsABarWithoutIcon() {
    let feed = TimelineEntry(
      id: UUID(), value: .nursing(start: now - 7 * 3600, end: nil, side: .left))
    let line = RecentLine(entries: [feed, bottle(now - 60)], running: feed.id, now: now)
    #expect(line.runningStart == now - 21_600)
    let marks = line.model.marks(width: 330, feedChip: 36, diaperChip: 32)
    #expect(!marks.contains { $0.id == feed.id })
    #expect(line.spoken == "In the last six hours, two feeds were logged.")
  }

  @Test func clockMovesOnQuartersAndChanges() {
    let quarter = Date(timeIntervalSinceReferenceDate: 800_000_100)
    let start = quarter - 3600
    #expect(RecentLine.clock(tick: quarter + 60, changed: start) == quarter)
    #expect(RecentLine.clock(tick: quarter + 14 * 60, changed: start) == quarter)
    #expect(RecentLine.clock(tick: quarter + 15 * 60, changed: start) == quarter + 900)
    #expect(RecentLine.clock(tick: quarter + 7 * 60, changed: quarter + 420) == quarter + 420)
  }

  @Test func speaksOneSentence() {
    func spoken(_ values: [Entry]) -> String {
      RecentLine(
        entries: values.map { TimelineEntry(id: UUID(), value: $0) }, running: nil, now: now
      ).spoken
    }
    let feed = Entry.bottle(date: now - 60, amount: nil)
    let diaper = Entry.diaper(date: now - 60, kind: .wet)
    let pump = Entry.pump(end: now - 60, amount: nil, duration: nil)
    #expect(spoken([]) == "No feeds, pumps or diapers logged in the last six hours.")
    #expect(spoken([diaper]) == "In the last six hours, one diaper was logged.")
    #expect(
      spoken([feed, diaper]) == "In the last six hours, one feed and one diaper were logged.")
    #expect(
      spoken([feed, pump, diaper, feed, diaper, feed, diaper])
        == "In the last six hours, three feeds, one pump and three diapers were logged.")
  }
}
