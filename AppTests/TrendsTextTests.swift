import Core
import Foundation
import Testing

struct TrendsTextTests {
  private let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    calendar.firstWeekday = 2
    return calendar
  }()
  private var now: Date { date(12, 1) }

  private func text(
    _ unit: VolumeUnit = .milliliters, growth: GrowthUnits = .metric
  ) -> TrendsText {
    TrendsText(
      calendar: calendar, locale: Locale(identifier: "en_US"), volumeUnit: unit,
      growthUnits: growth)
  }

  private func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
  }

  private func milliliters(_ value: Double) -> Volume { Volume(value: value, unit: .milliliters) }

  private func values(_ entries: [Entry]) -> TrendsValues {
    let day = calendar.startOfDay(for: entries[0].date)
    let items = entries.map { TimelineEntry(id: UUID(), value: $0) }
    return Trends(entries: items, calendar: calendar).values(on: day)
  }

  @Test func totalsConvertOnceAndKeepWholeMilliliters() {
    #expect(text().volume(1235) == "1,235 mL")
    #expect(text().volume(236.588) == "237 mL")
    #expect(text(.fluidOunces).volume(1235) == "41.8 fl oz")
    #expect(text(.fluidOunces).volume(12 * 29.5735295625) == "12 fl oz")
    #expect(text(.fluidOunces).volume(29.5735295625, spoken: true) == "1 fluid ounce")
  }

  @Test func feedingNamesWhatIsKnown() {
    let day = date(11, 5, 9)
    func headline(_ entries: [Entry]) -> [String] {
      let line = text().headline(
        .feeding, values: values(entries), latest: nil, field: .weight, range: "Nov 2")
      return [line.value, line.detail]
    }
    let nursing = Entry.nursing(start: day, end: day + 480, side: .left)
    let known = Entry.bottle(date: day, amount: milliliters(240), milk: .formula)
    let missing = Entry.bottle(date: day, amount: nil, milk: .formula)
    #expect(headline([known, missing, nursing]) == ["240 mL", "Bottle · 1 nursing session"])
    #expect(headline([missing, nursing]) == ["No amounts recorded", "1 bottle · 1 nursing session"])
    #expect(headline([nursing, nursing]) == ["2 nursing sessions", "No bottles"])
    #expect(headline([.note(date: day, text: "Nap")]) == ["No feeds", "Nov 2"])
    let one = "1 bottle without an amount"
    #expect(text().missing(.feeding, values: values([known, missing])) == one)
    #expect(text().missing(.feeding, values: values([known, nursing])) == nil)
    let both = text().summary(.feeding, values: values([known, nursing]))
    #expect(both == "240 mL · 1 nursing session")
  }

  @Test func otherCategoriesHaveOneValueAndItsParts() {
    let day = date(11, 5, 9)
    let changes = [DiaperKind.wet, .mixed, .wet].map { Entry.diaper(date: day, kind: $0) }
    let diapers = text().headline(
      .diapers, values: values(changes), latest: nil, field: .weight, range: "")
    #expect(diapers.value == "3 diapers")
    #expect(diapers.detail == "2 wet · 0 dirty · 1 mixed")
    let known = Entry.pump(end: day, amount: milliliters(90), duration: nil)
    let missing = Entry.pump(end: day, amount: nil, duration: nil)
    func summary(_ values: TrendsValues, before: Bool = false) -> String {
      text().summary(.pumping, values: values, beforeFirstEntry: before)
    }
    #expect(summary(values([known, missing])) == "90 mL · 2 sessions")
    #expect(summary(values([missing])) == "No amounts recorded · 1 session")
    #expect(summary(TrendsValues()) == "No pumping sessions")
    #expect(summary(TrendsValues(), before: true) == "Before first entry")
    let one = "1 session without an amount"
    #expect(text().missing(.pumping, values: values([known, missing])) == one)
  }

  @Test func growthShowsTheLatestReadingInTheChosenUnit() throws {
    let measurement = GrowthMeasurement(weight: Weight(value: 5.2, unit: .kilograms))
    let entry = TimelineEntry(
      id: UUID(), value: .growth(date: date(11, 29, 12), measurement: measurement))
    let trends = Trends(entries: [entry], calendar: calendar)
    let latest = try #require(trends.readings(.weight, on: date(11, 29)).last)
    func headline(_ units: GrowthUnits, _ latest: TrendsReading?) -> [String] {
      let line = text(growth: units).headline(
        .growth, values: TrendsValues(), latest: latest, field: .weight, range: "Oct 12")
      return [line.value, line.detail]
    }
    #expect(headline(.metric, latest) == ["5.2 kg", "Latest weight · Nov 29"])
    #expect(headline(.imperial, latest) == ["11 lb 7.4 oz", "Latest weight · Nov 29"])
    #expect(headline(.metric, nil) == ["No readings", "Weight · Oct 12"])
  }

  @Test func footnoteNamesALogStartInsideThePeriod() {
    let week = TrendsPeriod(.week, containing: date(10, 21), calendar: calendar)
    let missing = values([.bottle(date: date(10, 25), amount: nil, milk: nil)])
    func note(_ values: TrendsValues, _ start: Date?) -> String? {
      text().footnote(.feeding, values: values, logStart: start, period: week)
    }
    #expect(note(TrendsValues(), date(10, 21)) == "Log starts Wednesday, Oct 21")
    #expect(note(missing, date(10, 21)) == "Log starts Oct 21 · 1 bottle without an amount")
    #expect(note(TrendsValues(), date(10, 19)) == nil)
    #expect(note(missing, date(10, 1)) == "1 bottle without an amount")
  }

  @Test func rangesNameAnotherYear() {
    let week = TrendsPeriod(.week, containing: date(11, 5), calendar: calendar)
    let month = TrendsPeriod(.month, containing: date(11, 5), calendar: calendar)
    let range = text().range(week, now: now).filter { !$0.isWhitespace }
    #expect(range == "Nov2–8")
    #expect(text().range(month, now: now) == "November")
    #expect(text().range(month, now: now + 86_400 * 60) == "November 2026")
    #expect(week.days.map { text().weekday($0) } == ["M", "T", "W", "Th", "F", "Sa", "Su"])
  }

  @Test func daysAreSpokenInFull() {
    let day = date(11, 5)
    func spoken(_ category: TrendsCategory, _ values: TrendsValues, before: Bool = false) -> String {
      text().spokenDay(
        day, category: category, values: values, growth: (.weight, []),
        beforeFirstEntry: before)
    }
    let feeds = values([
      .nursing(start: day, end: day + 480, side: .left),
      .bottle(date: day, amount: milliliters(60), milk: .formula),
      .bottle(date: day, amount: milliliters(180), milk: .breastMilk),
      .bottle(date: day, amount: nil, milk: nil),
    ])
    let start = "Thursday, November 5. Selected."
    #expect(
      spoken(.feeding, feeds)
        == "\(start) Bottle 240 milliliters. Breast milk 180 milliliters. "
        + "Formula 60 milliliters. 1 nursing session. 1 bottle without an amount.")
    #expect(spoken(.pumping, feeds) == "\(start) No entries.")
    #expect(spoken(.pumping, TrendsValues(), before: true) == "\(start) Before first entry.")
  }

  @Test func rowsNameWhatWasNotRecorded() {
    let day = date(11, 5, 9)
    func row(_ entry: Entry) -> [String?] {
      let row = text(.fluidOunces).row(TimelineEntry(id: UUID(), value: entry))
      return [row.title, row.detail]
    }
    let four = Volume(value: 4, unit: .fluidOunces)
    #expect(row(.bottle(date: day, amount: four, milk: .formula)) == ["Formula · 4 fl oz", nil])
    let unknown = row(.bottle(date: day, amount: four, milk: nil))
    #expect(unknown == ["Bottle · 4 fl oz", "Milk type not recorded"])
    #expect(row(.bottle(date: day, amount: nil, milk: .formula)) == ["Formula · No amount", nil])
    let left = row(.nursing(start: day, end: day + 480, side: .left))
    #expect(left == ["Nursing, left · 8min", nil])
    let sideless = row(.nursing(start: day, end: day + 720, side: nil))
    #expect(sideless == ["Nursing · 12min", "Side not recorded"])
    #expect(row(.pump(end: day, amount: nil, duration: nil)) == ["Pump · No amount", nil])
    #expect(row(.diaper(date: day, kind: .mixed)) == ["Mixed", nil])
  }

  @Test func scaleHasRoundLines() {
    #expect(TrendsScale.columns(270).labels == [300, 150, 0])
    #expect(TrendsScale.columns(4).labels == [4, 2, 0])
    #expect(TrendsScale.columns(7, whole: true).labels == [8, 4, 0])
    #expect(TrendsScale.columns(1, whole: true).labels == [2, 1, 0])
    for (values, lines) in [([4.9, 5.05, 5, 5.2], [5.4, 5.1, 4.8]), ([5.2], [5.3, 5.2, 5.1])] {
      for (label, line) in zip(TrendsScale.line(values).labels, lines) {
        #expect(abs(label - line) < 0.0001)
      }
    }
  }

  @Test func imperialWeightScaleReadsInPoundsAndOunces() {
    func ticks(_ ounces: [Double]) -> [String] {
      TrendsScale.pounds(ounces.map { $0 / 16 }).labels.map(text(growth: .imperial).tick)
    }
    #expect(ticks([144.8, 146.4, 148.2]) == ["9 lb 6 oz", "9 lb 2 oz", "8 lb 14 oz"])
    #expect(ticks([148.2]) == ["9 lb 8 oz", "9 lb 4 oz", "9 lb"])
    #expect(ticks([140, 150]) == ["9 lb 8 oz", "9 lb", "8 lb 8 oz"])
    #expect(ticks([112, 272]) == ["18 lb", "12 lb", "6 lb"])
    #expect(ticks([2]) == ["8 oz", "4 oz", "0 lb"])
  }

  @Test func imperialWeightIsCompactOnScreenAndSpokenInFull() {
    let entry = TimelineEntry(
      id: UUID(),
      value: .growth(
        date: date(11, 29, 9),
        measurement: GrowthMeasurement(weight: Weight(value: 9 + 4.2 / 16, unit: .pounds))))
    let text = text(growth: .imperial)
    let row = text.row(entry)
    #expect(row.title == "Weight 9 lb 4.2 oz")
    #expect(row.spoken == "November 29. Weight 9 pounds 4.2 ounces.")
    let trends = Trends(entries: [entry], calendar: calendar)
    let day = calendar.startOfDay(for: date(11, 29))
    let spoken = text.spokenDay(
      day, category: .growth, values: trends.values(on: day),
      growth: (.weight, trends.entries(.growth, on: day)), beforeFirstEntry: false)
    #expect(spoken.contains("9 pounds 4.2 ounces"))
  }
}
