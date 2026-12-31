import Core
import Foundation
import SwiftUI
import Testing

struct GrowthChartLayoutTests {
  private static let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    calendar.firstWeekday = 2
    return calendar
  }()
  private static let birth = BirthDate(text: "2026-08-06")!
  private static let table = try? GrowthTable(
    csv: Data(
      contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "App/WHOGrowth/who-by-day.csv")))

  private struct Chart {
    let data: GrowthChartData
    let layout: GrowthChartLayout
  }

  private func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    Self.calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
  }

  private func chart(
    _ readings: Readings, _ field: TrendsGrowthField = .weight, units: GrowthUnits = .metric,
    span: TrendsPeriod.Span = .allTime, details: Bool = true, estimate: Bool = true,
    size: CGSize = CGSize(width: 402, height: 270), type: DynamicTypeSize = .large,
    weights: [Reading]? = nil
  ) -> Chart {
    let events = (weights ?? readings.weights).map { reading in
      let length = Length(value: 40 + reading.kilograms * 3, unit: .centimeters)
      return CareEvent(
        date: date(reading.month, reading.day, reading.hour),
        kind: .growth(
          GrowthMeasurement(
            weight: Weight(value: reading.kilograms, unit: .kilograms), length: length,
            headCircumference: Length(value: 30 + reading.kilograms * 1.6, unit: .centimeters))))
    }
    let entries = Timeline(events: events).entries
    let now = readings.today.map { date($0.month, $0.day, $0.hour) } ?? events.last!.date
    let calendar = Self.calendar
    let text = TrendsText(
      calendar: calendar, locale: Locale(identifier: "en_US"), volumeUnit: .milliliters,
      growthUnits: units,
      percentiles: details
        ? GrowthPercentiles(
          table: Self.table!, details: BirthDetailValues(birthDate: Self.birth, sex: .female),
          entries: entries, calendar: calendar) : nil)
    let period =
      span == .allTime
      ? TrendsPeriod(since: Self.birth.start(in: calendar), through: now, calendar: calendar)
      : TrendsPeriod(span, containing: now, calendar: calendar)
    let trends = Trends(entries: entries, calendar: calendar)
    let data = GrowthChartData(
      trends: trends, period: period, field: field, text: text,
      margin: GrowthChartData.margin(width: size.width, days: period.days.count), now: now,
      band: estimate ? text.percentiles?.band(after: trends.weighings, now: now) : nil)
    let fonts = GrowthChartFonts(type, compact: size.height < GrowthChartLayout.compactHeight)
      .fitting(data.readings.values, in: size.width)
    return Chart(
      data: data,
      layout: GrowthChartLayout(
        data.input(
          width: size.width, height: size.height, fonts: fonts, grows: type.isAccessibilitySize)))
  }

  /// Every point of a line one step at a time, so this check shares nothing with the layout's own.
  private func samples(_ line: [CGPoint]) -> [CGPoint] {
    line.prefix(1)
      + zip(line, line.dropFirst()).flatMap { start, end in
        let count = max(Int(hypot(end.x - start.x, end.y - start.y)), 1)
        return (1...count).map { step in
          let part = CGFloat(step) / CGFloat(count)
          return CGPoint(
            x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
        }
      }
  }

  private func problems(_ layout: GrowthChartLayout) -> [String] {
    var texts = zip(["top", "middle", "bottom"], layout.scaleLabels).map { ($0, $1) }
    texts.append(("reading", layout.reading))
    texts += layout.ranks.enumerated().compactMap { line, name in
      name.map { ("rank \(line)", $0) }
    }
    if let credit = layout.credit { texts.append(("credit", credit)) }
    var found: [String] = []
    if layout.ranks.count != layout.curves.count { found.append("\(layout.ranks.count) ranks") }
    // Only its own line has a gap for a name.
    let lines = layout.curves(around: layout.ranks)
    for (index, (name, frame)) in texts.enumerated() {
      if frame.minX < 0 || frame.maxX > layout.width { found.append("\(name) outside") }
      let dot = frame.insetBy(dx: -5.5, dy: -5.5)
      if layout.points.contains(where: dot.contains) { found.append("\(name) on a point") }
      if samples(layout.points).contains(where: frame.insetBy(dx: -1.5, dy: -1.5).contains) {
        found.append("\(name) on the path")
      }
      if lines.contains(where: { samples($0).contains(where: frame.contains) }) {
        found.append("\(name) on a curve")
      }
      if touches(layout.shade, frame) { found.append("\(name) on the shade") }
      for other in texts[(index + 1)...] where other.1.intersects(frame) {
        found.append("\(name) on \(other.0)")
      }
    }
    let inside = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
      .insetBy(dx: 5.5, dy: 5.5)
    if !layout.points.allSatisfy(inside.contains) { found.append("cut point") }
    return found
  }

  private func touches(_ shade: [[CGPoint]], _ frame: CGRect) -> Bool {
    guard shade.count == 2 else { return false }
    let area = CGMutablePath()
    area.addLines(between: shade[0] + shade[1].reversed())
    return stride(from: frame.minX, through: frame.maxX, by: 2).contains { left in
      stride(from: frame.minY, through: frame.maxY, by: 2).contains { top in
        area.contains(CGPoint(x: left, y: top))
      }
    }
  }

  @Test(arguments: Readings.allCases, TrendsGrowthField.allCases)
  func nothingTouches(readings: Readings, field: TrendsGrowthField) {
    for units in [GrowthUnits.metric, .imperial] {
      for span in [TrendsPeriod.Span.week, .month, .allTime] {
        for (size, type) in [
          (CGSize(width: 375, height: 164), DynamicTypeSize.large),
          (CGSize(width: 402, height: 270), .large), (CGSize(width: 440, height: 270), .xxxLarge),
          (CGSize(width: 402, height: 316), .accessibility5),
        ] {
          for details in [true, false] {
            let chart = chart(
              readings, field, units: units, span: span, details: details, size: size, type: type)
            let found = problems(chart.layout)
            #expect(
              found.isEmpty,
              "\(readings) \(field) \(units) \(span) \(size) \(type) \(details): \(found)")
            #expect(chart.layout.scaleLabels.allSatisfy { $0.minX == 24 })
            #expect(chart.layout.reading.minX == 24)
          }
        }
      }
    }
  }

  /// The widest value of all days decides, and a line below the percentile stays free.
  @Test func readingHasRoomForEveryDay() {
    let chart = chart(.full, units: .imperial)
    let fonts = GrowthChartFonts(.large)
    let days = chart.data.readings.values
    #expect(days.count == 7)
    for day in days {
      #expect(fonts.size(day.value, fonts.value).width <= chart.layout.reading.width)
      #expect(fonts.size(day.percentile!, fonts.detail).width <= chart.layout.reading.width)
    }
    let words = fonts.value.lineHeight + 2 * fonts.detail.lineHeight
    #expect(chart.layout.reading.height >= words)
  }

  @Test func scaleValuesAreRound() {
    let metric = chart(.full).layout.scale
    #expect([metric.bottom, metric.middle, metric.top] == [2.5, 4.5, 6.5])
    let pounds = chart(.full, units: .imperial, span: .week)
    for value in [pounds.layout.scale.bottom, pounds.layout.scale.middle, pounds.layout.scale.top] {
      #expect((value * 8).rounded() == value * 8, "\(value) lb is no whole pair of ounces")
    }
    #expect(pounds.data.scaleLabel(12.5) == "12 lb 8 oz")
    #expect(chart(.full, .head, units: .imperial).data.scaleLabel(15.5) == "15.5 in")
  }

  /// Heavy at first, then light: only the lower left stays free.
  @Test func readingMovesDownOnTheSameEdge() {
    let points = [0.2, 1, 2, 3, 4, 5, 6].map {
      GrowthChartLayout.Point(position: $0, value: 10 - pow($0, 0.5) * 0.4)
    }
    let layout = GrowthChartLayout(
      .init(
        width: 402, height: 270, days: 7, points: points,
        label: { _ in CGSize(width: 40, height: 16) },
        reading: CGSize(width: 150, height: 78)))
    #expect(layout.reading.minX == 24)
    #expect(layout.reading.minY > layout.height / 2)
    #expect(layout.reading.maxY < layout.scaleLabels[2].minY)
    #expect(problems(layout).isEmpty)
  }

  @Test func outlineMovesOnlyTheLabelItTouches() {
    var moved = 0
    for span in [TrendsPeriod.Span.week, .month, .allTime] {
      let layout = chart(.full, span: span).layout
      for day in 0..<layout.days {
        let sides = GrowthSegment.sides(of: layout.outline(day))
        for (before, after) in zip(layout.ranks, layout.ranks(selected: day)) {
          let touched = before.map { GrowthChartLayout.touches(sides, $0) } ?? false
          #expect((before != after) == touched, "\(span) day \(day)")
          if touched { moved += 1 }
          #expect(
            !(after.map { GrowthChartLayout.touches(sides, $0) } ?? false), "\(span) day \(day)")
        }
      }
    }
    #expect(moved > 0)
  }

  @Test func outlineHoldsTheReadingsOfItsDay() {
    let layout = chart(.twoADay, span: .week).layout
    for (point, day) in zip(layout.points, [0, 0, 3, 3]) {
      #expect(
        layout.outline(day).insetBy(dx: 0, dy: 5).contains(
          CGPoint(x: layout.outline(day).midX, y: point.y)))
    }
  }

  @Test func tapFindsItsDay() {
    let week = chart(.full, span: .week).layout
    #expect(week.day(at: 0, nearReadings: false) == 0)
    #expect(week.day(at: 402, nearReadings: false) == 6)
    #expect(week.day(at: week.x(3.5), nearReadings: false) == 3)
    let all = chart(.full).layout
    let day = 27  // September 2
    #expect(all.day(at: all.x(27.3) + 15, nearReadings: true) == day)
    #expect(all.day(at: all.x(41.5), nearReadings: true) == 41)
    #expect(all.day(at: 0, nearReadings: true) == 0)
    #expect(all.day(at: 402, nearReadings: true) == 92)
  }

  /// The curves run on to both edges of the screen, but not beyond the table.
  @Test func curvesReachTheEdges() {
    let week = chart(.full, span: .week).layout
    let year = chart(.year).layout
    #expect(week.curves.allSatisfy { $0.first!.x <= 0 && $0.last!.x >= week.width })
    #expect(year.curves.allSatisfy { $0.first!.x >= 12 && $0.last!.x >= year.width })
  }
}

extension GrowthChartLayoutTests {
  /// 57 g typed instead of 5700 g, or 5700 kg: no scale lifts the small readings off the bottom line.
  @Test(arguments: 0..<7, [0.01, 1000])
  func typoStaysInTheChart(index: Int, factor: Double) {
    var weights = Readings.full.weights
    let right = weights[index]
    weights[index] = Reading(right.month, right.day, right.kilograms * factor)
    for units in [GrowthUnits.metric, .imperial] {
      for span in [TrendsPeriod.Span.week, .month, .allTime] {
        for size in [CGSize(width: 375, height: 164), CGSize(width: 402, height: 270)] {
          for details in [true, false] {
            let chart = chart(
              .full, units: units, span: span, details: details, size: size, weights: weights)
            let layout = chart.layout
            let name = "\(units) \(span) \(size) \(details)"
            let marks = layout.points + layout.curves.joined()
            #expect(marks.allSatisfy { (0...layout.height).contains($0.y) }, "\(name)")
            #expect(chart.data.points.allSatisfy { $0.value <= layout.scale.top }, "\(name)")
            #expect(layout.scale.bottom >= 0 && layout.reading.minX == 24, "\(name)")
            // A small first reading stands right below the zero label.
            let allowed = ["cut point", "bottom on the path", "bottom on a point"]
            let found = problems(layout).filter { !allowed.contains($0) }
            #expect(found.isEmpty, "\(name) \(layout.scale): \(found)")
          }
        }
      }
    }
  }

  @Test func datesKeepTodayAndNeverTouch() {
    for span in [TrendsPeriod.Span.week, .month, .allTime] {
      for type in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
        let chart = chart(.full, span: span, type: type)
        let dates = chart.data.dates(
          now: date(11, 6, 12), layout: chart.layout, fonts: GrowthChartFonts(type))
        #expect(dates.count >= 2 && (type != .large || dates.contains { $0.text == "Today" }))
        for (left, right) in zip(dates, dates.dropFirst()) {
          #expect(left.frame.maxX + 5 < right.frame.minX, "\(span) \(type)")
        }
        #expect(dates.allSatisfy { $0.frame.minX >= 8 && $0.frame.maxX <= 394 })
      }
    }
  }
}

extension GrowthChartLayoutTests {
  /// Only a wedge from the last point to noon today, ±5 % there, and all of it on the scale.
  @Test(arguments: [
    (Readings.band, TrendsPeriod.Span.allTime, 140), (.band, .month, 23), (.bandWeek, .week, 6),
  ])
  func shadeEndsToday(readings: Readings, span: TrendsPeriod.Span, today: Int) throws {
    for units in [GrowthUnits.metric, .imperial] {
      let chart = chart(readings, units: units, span: span)
      let shade = try #require(chart.data.shade)
      let last = try #require(chart.data.points.last)
      #expect(shade.low.first == last && shade.high.first == last)
      let (low, high) = (try #require(shade.low.last), try #require(shade.high.last))
      #expect(low.position == Double(today) + 0.5 && high.position == low.position)
      #expect(abs(high.value / low.value - 1.05 / 0.95) < 0.0001)
      let widths = zip(shade.low, shade.high).map { $1.value - $0.value }
      #expect(zip(widths, widths.dropFirst()).allSatisfy { $0 < $1 })
      let scale = chart.layout.scale
      #expect(low.value >= scale.bottom && high.value <= scale.top)
      if readings == .band {
        let pound = units == .metric ? 1 : 0.45359237
        #expect(abs(low.value * pound - 6.208) < 0.002)
        #expect(abs(high.value * pound - 6.862) < 0.002)
      }
    }
  }

  /// 43 g or 4300 kg typed between good weighings doesn't rule out the estimate.
  @Test(arguments: [0.043, 4300], [GrowthUnits.metric, .imperial])
  func shadeStaysInTheChartWithATypo(kilograms: Double, units: GrowthUnits) {
    var weights = Readings.band.weights
    weights.insert(Reading(9, 15, kilograms), at: 1)
    for size in [CGSize(width: 375, height: 164), CGSize(width: 402, height: 270)] {
      let layout = chart(.band, units: units, size: size, weights: weights).layout
      let name = "\(units) \(size) \(layout.scale)"
      #expect(layout.shade.count == 2, "\(name)")
      #expect(layout.shade.joined().allSatisfy { (0...layout.height).contains($0.y) }, "\(name)")
      let allowed = ["cut point", "bottom on the path", "bottom on a point"]
      let found = problems(layout).filter { !allowed.contains($0) }
      #expect(found.isEmpty, "\(name): \(found)")
    }
  }

  @Test func noShadeWithoutAnEstimate() {
    #expect(chart(.full).data.shade == nil)
    #expect(chart(.band, details: false).data.shade == nil)
    #expect(chart(.band, .length).data.shade == nil)
    #expect(chart(.band, .head).data.shade == nil)
    // Its week has no weighing.
    #expect(chart(.band, span: .week).data.shade == nil)
  }

  /// The estimate changes nothing that is read, only what is drawn.
  @Test func readingsHoldNoEstimate() {
    let with = chart(.band).data
    #expect(with.readings == chart(.band, estimate: false).data.readings)
    #expect(with.points == chart(.band, estimate: false).data.points)
    #expect(with.latest?.value == "6.3 kg")
    #expect(with.latest?.details == ["41st percentile", "+25 g a day since Oct 26"])
    #expect(with.readings[81]?.gain == "+25 g a day since Aug 6")
    #expect(with.readings[0]?.gain == nil)
    #expect(chart(.band, .length).data.readings.values.allSatisfy { $0.gain == nil })
    #expect(
      chart(.band, units: .imperial, details: false).data.latest?.details
        == ["+0.9 oz a day since Oct 26"])
  }
}
