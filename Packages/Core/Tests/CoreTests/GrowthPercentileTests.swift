import CryptoKit
import Foundation
import Testing

@testable import Core

private let repository = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

struct GrowthPercentileTests {
  private let table: GrowthTable
  private let bytes: Data

  init() throws {
    bytes = try Data(
      contentsOf: repository.appendingPathComponent("App/WHOGrowth/who-by-day.csv"))
    table = try GrowthTable(csv: bytes)
  }

  @Test func theFileIsTheOneCDCPublishes() {
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    #expect(hash == "3d8315bfc02d6bc1c0a8fbdb00528b06557ca7d756d0bf64c7030e894ce47592")
  }

  /// The printed columns of CDC's six monthly files, at the nearest day.
  @Test(arguments: BabySex.allCases, TrendsGrowthField.allCases)
  func monthlyTablesAgree(sex: BabySex, field: TrendsGrowthField) throws {
    let name = "\(sex == .female ? "girls" : "boys")-\(field.rawValue).csv"
    let text = try String(
      contentsOf: repository.appendingPathComponent("docs/growth-tables/\(name)"),
      encoding: .utf8)
    // Swift reads a byte order mark as part of the first cell.
    let lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: ",") }
    #expect(
      lines[0].dropFirst(4).map(String.init) == [
        "2nd (2.3rd)", "5th", "10th", "25th", "50th", "75th", "90th", "95th", "98th (97.7th)",
      ])
    #expect(lines.count == 26)
    let printed = [2.275, 5, 10, 25, 50, 75, 90, 95, 97.725]
    for cells in lines.dropFirst() {
      let numbers = try cells.map { try #require(Double($0)) }
      let day = min(Int((numbers[0] * 30.4375).rounded()), GrowthTable.lastDay)
      let row = try #require(table.row(field, sex: sex, day: day))
      for (value, expected) in zip(numbers.dropFirst(4), printed) {
        let percentile = 50 * erfc(-row.score(value) / 2.0.squareRoot())
        #expect(
          abs(percentile - expected) < 1.5,
          "\(name) month \(numbers[0]): \(percentile), \(expected)")
      }
    }
  }

  @Test func linesAreTheQuartiles() throws {
    let lines = try #require(table.lines(.weight, sex: .female, day: 92))
    let found = lines.map { table.percentile(.weight, $0, sex: .female, day: 92) }
    #expect(found == [25, 50, 75])
  }

  @Test func everyDayOfTwoYearsHasANumber() {
    for day in [0, 1, 14, 30, 31, 729, 730] {
      for field in TrendsGrowthField.allCases {
        let middle = table.lines(field, sex: .male, day: day)?[1] ?? 0
        #expect(table.percentile(field, middle, sex: .male, day: day) == 50, "Day \(day)")
      }
    }
    for day in [-1, 731] {
      #expect(table.percentile(.weight, 4, sex: .male, day: day) == nil)
      #expect(table.lines(.weight, sex: .male, day: day) == nil)
    }
  }

  @Test func endsStayWithin1And99() {
    #expect(table.percentile(.weight, 2, sex: .female, day: 0) == 1)
    #expect(table.percentile(.weight, 5, sex: .female, day: 0) == 99)
    #expect(table.percentile(.length, 590, sex: .female, day: 90) == nil)
    #expect(table.percentile(.weight, 0.2, sex: .female, day: 90) == nil)
  }

  @Test func damagedFilesAreRefused() {
    let text = String(bytes: bytes, encoding: .utf8) ?? ""
    let lines = text.split(whereSeparator: \.isNewline)
    for bad in [
      "", lines.dropLast().joined(separator: "\n"), lines.dropFirst().joined(separator: "\n"),
      text.replacingOccurrences(of: "_wei_m", with: "_wei_x"),
    ] {
      #expect(throws: GrowthTableError.invalidFile) { try GrowthTable(csv: Data(bad.utf8)) }
    }
  }

  // MARK: One log

  private func percentiles(
    _ measurements: [(Date, GrowthMeasurement)], born: String? = "2026-08-06",
    sex: BabySex? = .female, calendar: Calendar = trendsCalendar("UTC")
  ) -> (found: GrowthPercentiles, ids: [UUID])? {
    let events = measurements.map { CareEvent(date: $0.0, kind: .growth($0.1)) }
    let details = BirthDetailValues(birthDate: born.flatMap(BirthDate.init(text:)), sex: sex)
    return GrowthPercentiles(
      table: table, details: details, entries: Timeline(events: events).entries,
      calendar: calendar
    ).map { ($0, events.map(\.id)) }
  }

  private func day(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    trendsDate(month, day, hour, 0, trendsCalendar("UTC"))
  }

  @Test func unitsDoNotChangeThePercentile() throws {
    let grams = Weight(value: 5_216.31, unit: .grams)
    let pounds = Weight(value: 11.5, unit: .pounds)
    let (found, ids) = try #require(
      percentiles([
        (day(11, 6), GrowthMeasurement(weight: grams)),
        (day(11, 6, 13), GrowthMeasurement(weight: pounds)),
      ]))
    let first = try #require(found.percentile(.weight, of: ids[0]))
    #expect(found.percentile(.weight, of: ids[1]) == first)
  }

  @Test func impossibleValueLeavesTheOtherFields() throws {
    let measurement = GrowthMeasurement(
      weight: Weight(value: 5.7, unit: .kilograms),
      length: Length(value: 590, unit: .centimeters),
      headCircumference: Length(value: 39.5, unit: .centimeters))
    let (found, ids) = try #require(
      percentiles([(day(11, 6), measurement), (day(8, 5), measurement)]))
    #expect(found.percentile(.weight, of: ids[0]) != nil)
    #expect(found.percentile(.length, of: ids[0]) == nil)
    #expect(found.percentile(.head, of: ids[0]) != nil)
    #expect(found.percentile(.weight, of: ids[1]) == nil, "Measured before birth")
  }

  @Test func bothDetailsAreNeeded() {
    #expect(percentiles([], born: nil) == nil)
    #expect(percentiles([], sex: nil) == nil)
    #expect(percentiles([]) != nil)
  }

  /// Late on the day before the clocks change, in the old and in a new time zone.
  @Test(arguments: ["America/Los_Angeles", "Europe/Berlin", "Pacific/Auckland"])
  func ageCountsCalendarDays(zone: String) throws {
    let calendar = trendsCalendar(zone)
    let birth = try #require(BirthDate(text: "2028-02-28"))
    for (month, day, age) in [(2, 28, 0), (2, 29, 1), (3, 1, 2), (4, 10, 42), (11, 6, 252)] {
      for hour in [0, 23] {
        let date = trendsDate(month, day, hour, 30, calendar, year: 2028)
        #expect(birth.days(until: BirthDate(date, calendar: calendar)) == age)
      }
    }
    #expect(BirthDate(birth.start(in: calendar), calendar: calendar) == birth)
  }

  @Test func onlyRealDatesAreRead() {
    for text in ["2026-02-29", "2026-13-01", "26-01-01", "2026-1-01", "0000-01-01", "+026-01-01"] {
      #expect(BirthDate(text: text) == nil, "\(text)")
    }
    #expect(BirthDate(text: "2028-02-29")?.text == "2028-02-29")
  }
}
