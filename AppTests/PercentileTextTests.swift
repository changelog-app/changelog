import Core
import CoreGraphics
import Foundation
import Testing

struct PercentileTextTests {
  private let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()
  private let birth = BirthDate(text: "2026-08-06")!
  private let weight = Weight(value: 5700, unit: .grams)

  private func date(_ month: Int, _ day: Int, year: Int = 2026) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 9))!
  }

  private func text(_ entries: [TimelineEntry], units: GrowthUnits = .metric) throws -> TrendsText {
    let repository = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
    let table = try GrowthTable(
      csv: Data(contentsOf: repository.appending(path: "App/WHOGrowth/who-by-day.csv")))
    return TrendsText(
      calendar: calendar, locale: Locale(identifier: "en_US"), volumeUnit: .milliliters,
      growthUnits: units,
      percentiles: GrowthPercentiles(
        table: table, details: BirthDetailValues(birthDate: birth, sex: .female),
        entries: entries, calendar: calendar))
  }

  private func entries() -> [TimelineEntry] {
    let events = [
      CareEvent(
        date: date(8, 1), kind: .growth(GrowthMeasurement(weight: weight))),
      CareEvent(
        date: date(11, 6),
        kind: .growth(
          GrowthMeasurement(
            weight: weight, length: .init(value: 590, unit: .centimeters),
            headCircumference: .init(value: 39, unit: .centimeters)))),
    ]
    return Timeline(events: events).entries.sorted { $0.value.date < $1.value.date }
  }

  private func plain() -> TrendsText {
    TrendsText(
      calendar: calendar, locale: Locale(identifier: "en_US"), volumeUnit: .milliliters,
      growthUnits: .metric)
  }

  private func since(_ start: Date, _ now: Date) -> TrendsPeriod {
    TrendsPeriod(since: start, through: now, calendar: calendar)
  }

  @Test func ordinals() {
    let endings = [
      1: "1st", 2: "2nd", 3: "3rd", 4: "4th", 11: "11th", 12: "12th", 13: "13th", 21: "21st",
      52: "52nd", 93: "93rd", 99: "99th",
    ]
    for (number, text) in endings {
      #expect(PercentileText.percentile(number) == "\(text) percentile")
    }
  }

  @Test func linesNamePercentilesOnlyWhereTheStandardsHaveThem() throws {
    let all = entries()
    let text = try text(all)
    #expect(text.measurements(all[0]) == [TrendsMeasurement(title: "Weight 5.7 kg")])
    #expect(
      text.measurements(all[1]) == [
        TrendsMeasurement(title: "Weight 5.7 kg", percentile: "41st percentile"),
        TrendsMeasurement(title: "Length 590 cm"),
        TrendsMeasurement(title: "Head size 39 cm", percentile: "33rd percentile"),
      ])
    #expect(text.spokenMeasurements(all[1])[0] == "Weight 5.7 kilograms, 41st percentile")
    #expect(text.hasPercentiles(all) && !text.hasPercentiles([all[0]]))
    #expect(plain().measurements(all[1]).allSatisfy { $0.percentile == nil })
  }

  @Test func poundsKeepTheirPercentile() throws {
    let all = entries()
    let lines = try text(all, units: .imperial).measurements(all[1])
    #expect(lines[0] == .init(title: "Weight 12 lb 9.1 oz", percentile: "41st percentile"))
  }

  @Test func allTimeNamesTheYearOnlyAfterOne() {
    let text = plain()
    let now = date(11, 6)
    #expect(text.allTime(since(date(8, 6), now), now: now) == "Aug 6 – Today")
    #expect(text.allTime(since(date(8, 6), now), now: now, spoken: true) == "August 6 to Today")
    #expect(text.allTime(since(now, now), now: now) == "Today")
    let later = date(8, 6, year: 2027)
    #expect(text.allTime(since(date(8, 6), later), now: later) == "Aug 2026 – Today")
  }

  @Test func timeLabelsNeverOverlap() {
    let text = plain()
    for (start, now) in [
      (date(11, 1), date(11, 1)), (date(11, 1), date(11, 6)), (date(10, 1), date(11, 6)),
      (date(8, 6), date(11, 6)), (date(8, 6), date(8, 6, year: 2027)),
      (date(8, 6), date(8, 6, year: 2036)),
    ] {
      let period = since(start, now)
      for width in [150.0, 300, 700] {
        let labels = text.timeLabels(period, width: width, labelWidth: 48)
        #expect(labels.last?.text == "Today" && labels.count <= 6)
        let last = CGFloat(max(period.days.count - 1, 1))
        let places = labels.dropLast().map { CGFloat($0.day) / last * width }
        for (left, right) in zip(places.dropFirst(), places.dropFirst(2)) {
          #expect(right - left >= 48 * 0.59, "\(labels) at \(width)")
        }
      }
    }
  }

  @Test func scaleHoldsReadingsAndCurves() {
    for values in [[3.2, 4.4, 5.7, 6.9], [590, 58.4, 62], [5.7], [2, 5.4, 3.8]] {
      let scale = TrendsScale.fitted(values)
      #expect(scale.bottom >= 0 && scale.bottom <= values.min()!)
      #expect(scale.top >= values.max()!)
      #expect(abs(scale.middle - scale.bottom - (scale.top - scale.middle)) < 0.001)
    }
  }
}
