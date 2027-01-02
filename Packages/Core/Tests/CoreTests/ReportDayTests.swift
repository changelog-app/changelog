import Foundation
import Testing

@testable import Core

struct ReportDayTests {
  private let version = ReportDay.Version(app: "1", system: "27.1")

  private func calendar(_ zone: String) throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    return calendar
  }

  /// The same date for both, and no hour that would tell the time zone.
  @Test(arguments: ["Pacific/Auckland", "America/Los_Angeles"])
  func aDayIsADateOnly(_ zone: String) throws {
    let calendar = try calendar(zone)
    let late = try #require(
      calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 23, minute: 41)))
    let day = ReportDay(late, calendar: calendar, version: version)
    #expect(day.date == Date(timeIntervalSince1970: 1_798_761_600))
    #expect(ReportDay.date(of: late + 3600, calendar: calendar) == day.date + 86_400)
  }

  @Test func oneDaySaysUsualAndSlowestButNotHowOften() throws {
    var day = ReportDay(.now, calendar: .current, version: version)
    for time in [70.0, 1_234, 90, 110] { day.add(.ringSave, time) }
    day.add(.listScroll, 12.4)
    // Longer than any save: the app was away in between.
    day.add(.trendsOpen, 31_000)
    day.add(.firstScreen, -1)
    day.add(.firstScreen, .nan)
    #expect(
      day.summary == [
        .init(speed: .ringSave, usual: 100, slowest: 1_250),
        .init(speed: .listScroll, usual: 10, slowest: 10),
      ])
  }

  @Test func theSlowestCountsHoweverLongTheDay() {
    var day = ReportDay(.now, calendar: .current, version: version)
    for _ in 0..<150 { day.add(.ringSave, 100) }
    for time in [900.0, 400, 2_000] { day.add(.ringSave, time) }
    #expect(day.summary == [.init(speed: .ringSave, usual: 100, slowest: 2_000)])
  }

  @Test func aFeatureCountsOnce() {
    var day = ReportDay(.now, calendar: .current, version: version)
    let first = day.use(.trends)
    let second = day.use(.trends)
    #expect(first && !second)
    #expect(day.features == [.trends])
  }

  @Test(arguments: [
    (0, ReportDay.LogSize.under500), (499, .under500), (500, .under3000), (2999, .under3000),
    (3000, .more),
  ])
  func theLengthOfTheLogIsRough(_ entries: Int, _ size: ReportDay.LogSize) {
    #expect(ReportDay.LogSize(entries: entries) == size)
  }

  @Test func daysNeedAYesAndEndWithIt() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let files = ReportFiles(directory: root.appending(path: "Reports"))
    defer { try? FileManager.default.removeItem(at: root) }
    var days = (0..<20).map {
      ReportDay(.now + Double($0) * 86_400, calendar: .current, version: version)
    }
    days[19].add(.drawerOpen, 200)
    _ = days[19].use(.plus)
    try files.save(days)
    #expect(!FileManager.default.fileExists(atPath: root.path))
    #expect(try files.consent() == nil)

    let consent = ReportFiles.Consent(since: .now)
    try files.agree(consent)
    try files.save(days)
    #expect(try files.consent()?.id == consent.id)
    #expect(files.days() == Array(days.suffix(ReportFiles.keptDays)))

    try files.erase()
    try files.save(days)
    #expect(files.days().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: files.directory.path))
  }
}
