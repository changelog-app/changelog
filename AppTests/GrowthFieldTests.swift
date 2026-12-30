import Core
import Foundation
import Testing

struct GrowthFieldTests {
  private let locale = Locale(identifier: "en_US")

  private func pounds(_ pounds: Double, _ ounces: Double) -> Weight {
    Weight(value: pounds + ounces / 16, unit: .pounds)
  }

  private func hinted(_ weight: Weight) -> GrowthDraft {
    GrowthDraft(lastReadings: GrowthMeasurement(weight: weight), units: .imperial)
  }

  private func texts(_ field: GrowthField, _ units: GrowthUnits) -> [String] {
    field.parts(in: units).map { field.text($0, in: units, locale: locale) }
  }

  private func placeholders(_ field: GrowthField, _ units: GrowthUnits) -> [String] {
    field.parts(in: units).map { field.placeholder($0, in: units, locale: locale) }
  }

  // MARK: Hints

  @Test func untouchedHintIsNeverSaved() {
    var draft = hinted(pounds(9, 3.2))
    #expect(placeholders(draft[.weight], .imperial) == ["9", "3.2"])
    #expect(texts(draft[.weight], .imperial) == ["", ""])
    #expect(!draft.canSave())

    // Focus writes the shown text back.
    draft[.weight].setText("", .pounds, in: .imperial, locale: locale)
    draft.switchUnits(to: .metric)
    draft.switchUnits(to: .imperial)
    #expect(draft.measurement == GrowthMeasurement())
    #expect(!draft.canSave())

    draft[.length].setText("21", .value, in: .imperial, locale: locale)
    #expect(
      draft.measurement == GrowthMeasurement(length: Length(value: 21, unit: .inches)))
    #expect(draft.canSave())
  }

  @Test func emptiedRowShowsTheLastReadingAgain() {
    var draft = hinted(pounds(9, 3.2))
    draft[.weight].setText("8", .pounds, in: .imperial, locale: locale)
    draft[.weight].setText("", .pounds, in: .imperial, locale: locale)
    draft[.weight].finishTyping()
    #expect(!draft[.weight].isSet)
    #expect(placeholders(draft[.weight], .imperial) == ["9", "3.2"])
    #expect(draft.measurement == GrowthMeasurement())
  }

  @Test func eachKindTakesItsOwnNewestReading() {
    func entry(_ day: Double, _ measurement: GrowthMeasurement) -> TimelineEntry {
      let date = Date(timeIntervalSinceReferenceDate: day * 86_400)
      return TimelineEntry(id: UUID(), value: .growth(date: date, measurement: measurement))
    }
    let old = Length(value: 50, unit: .centimeters)
    let new = Weight(value: 4200, unit: .grams)
    let last = GrowthDraft.lastReadings(in: [
      entry(1, GrowthMeasurement(weight: Weight(value: 4000, unit: .grams), length: old)),
      entry(3, GrowthMeasurement(weight: new)),
      entry(2, GrowthMeasurement(weight: Weight(value: 4100, unit: .grams))),
      TimelineEntry(id: UUID(), value: .note(date: .now, text: "Example note")),
    ])
    #expect(last == GrowthMeasurement(weight: new, length: old))
  }

  // MARK: Steps

  @Test func stepsStartAtTheHintAndCarryAcrossPounds() {
    var draft = hinted(pounds(9, 15.6))
    draft[.weight].step(up: true, in: .imperial)
    #expect(texts(draft[.weight], .imperial) == ["10", "0.6"])
    draft[.weight].step(up: false, in: .imperial)
    #expect(texts(draft[.weight], .imperial) == ["9", "15.6"])
    #expect(draft.canSave())
  }

  @Test(arguments: [
    (TrendsGrowthField.weight, GrowthUnits.metric, "50"), (.length, .metric, "0.5"),
    (.head, .metric, "0.5"), (.length, .imperial, "0.25"), (.head, .imperial, "0.25"),
  ])
  func stepsStartAtOneStepWithoutHistory(
    kind: TrendsGrowthField, units: GrowthUnits, first: String
  ) {
    var field = GrowthField(kind, nil, hint: nil)
    #expect(field.stepped(up: false, in: units) == nil)
    field.step(up: true, in: units)
    #expect(texts(field, units) == [first])
    #expect(field.stepped(up: false, in: units) == nil)
  }

  @Test func stepsKeepAFractionBetweenSteps() {
    let weight = Weight(value: 4212.34567, unit: .grams)
    var field = GrowthField(.weight, .weight(weight), hint: nil)
    field.step(up: true, in: .metric)
    #expect(field.quantity == .weight(Weight(value: 4262.34567, unit: .grams)))
  }

  // MARK: Typing

  @Test func onePartKeepsTheOtherFromTheHint() {
    var draft = hinted(pounds(9, 3.2))
    draft[.weight].setText("4.2", .ounces, in: .imperial, locale: locale)
    #expect(texts(draft[.weight], .imperial) == ["9", "4.2"])
    #expect(draft.measurement.weight == pounds(9, 4.2))
    draft[.weight].setText("", .ounces, in: .imperial, locale: locale)
    #expect(draft.measurement.weight == nil)
    #expect(placeholders(draft[.weight], .imperial) == ["9", "3.2"])
  }

  @Test func blankPartCountsAsZeroNextToATypedOne() {
    var field = GrowthField(.weight, nil, hint: nil)
    field.setText("9", .pounds, in: .imperial, locale: locale)
    #expect(field.quantity == .weight(pounds(9, 0)))
    field.setText("", .pounds, in: .imperial, locale: locale)
    #expect(!field.isSet)
    field.setText("12.5", .ounces, in: .imperial, locale: locale)
    #expect(field.quantity == .weight(pounds(0, 12.5)))
  }

  @Test(arguments: [
    (GrowthField.Part.ounces, "4..2", "Use one decimal point for ounces."),
    (.ounces, "4.25", "Use one decimal place for ounces."),
    (.ounces, "16", "Use 0 to 15.9 ounces."),
    (.pounds, "9.5", "Use a whole number for pounds."),
    (.pounds, "9a", "Use a whole number for pounds."),
    (.pounds, "0", "Enter a number greater than zero, or leave it blank."),
    (.ounces, "-1", "Enter a number greater than zero, or leave it blank."),
  ])
  func invalidTextStaysAndBlocksEverythingButClear(
    part: GrowthField.Part, text: String, message: String
  ) {
    var draft = GrowthDraft(units: .imperial)
    draft[.length].setText("21", .value, in: .imperial, locale: locale)
    draft[.weight].setText(text, part, in: .imperial, locale: locale)
    draft[.weight].finishTyping()
    #expect(draft[.weight].text(part, in: .imperial, locale: locale) == text)
    #expect(draft[.weight].message(locale: locale) == message)
    #expect(!draft.canSave())
    #expect(draft[.weight].stepped(up: true, in: .imperial) == nil)
    draft.switchUnits(to: .metric)
    #expect(draft.units == .imperial)

    draft[.weight].setText("", part, in: .imperial, locale: locale)
    #expect(draft.canSave())
    draft.switchUnits(to: .metric)
    #expect(draft.units == .metric)
  }

  @Test func decimalCommaIsReadAndNamed() {
    let german = Locale(identifier: "de_DE")
    var field = GrowthField(.length, nil, hint: nil)
    field.setText("53,5", .value, in: .metric, locale: german)
    #expect(field.quantity == .length(Length(value: 53.5, unit: .centimeters)))
    #expect(field.text(.value, in: .metric, locale: german) == "53,5")
    field.setText("53.5", .value, in: .metric, locale: german)
    #expect(field.isInvalid)
    field.setText("5,3,5", .value, in: .metric, locale: german)
    #expect(field.message(locale: german) == "Use one decimal comma for length.")
  }

  // MARK: Editing

  @Test func emptiedPartsRemoveOneReadingFromARecord() {
    let original = GrowthMeasurement(
      weight: Weight(value: 4200, unit: .grams), length: Length(value: 53, unit: .centimeters))
    var draft = GrowthDraft(original, units: .imperial)
    for part in [GrowthField.Part.pounds, .ounces] {
      draft[.weight].setText("", part, in: .imperial, locale: locale)
    }
    draft[.weight].finishTyping()
    #expect(!draft[.weight].isSet)
    #expect(placeholders(draft[.weight], .imperial) == ["0", "0"])
    #expect(draft.measurement == GrowthMeasurement(length: original.length))
    #expect(draft.canSave(replacing: original))
    draft[.length].setText("", .value, in: .imperial, locale: locale)
    #expect(!draft.canSave(replacing: original))
  }

  @Test(arguments: [4200, 4212.34567])
  func unitSwitchesKeepTheQuantity(grams: Double) {
    let original = GrowthMeasurement(
      weight: Weight(value: grams, unit: .grams),
      headCircumference: Length(value: 34.1234, unit: .centimeters))
    var draft = GrowthDraft(original)
    for units in [GrowthUnits.imperial, .metric, .imperial, .metric] {
      draft.switchUnits(to: units)
      let field = draft[.weight]
      for part in field.parts(in: units) {
        draft[.weight].setText(
          field.text(part, in: units, locale: locale), part, in: units, locale: locale)
      }
    }
    #expect(draft.measurement == original)
    draft.switchUnits(to: .imperial)
    if grams == 4200 { #expect(texts(draft[.weight], .imperial) == ["9", "4.2"]) }
  }

  @Test(arguments: [4.2, 1e306])
  func lengthOnlyEditKeepsDecodedLegacyWeight(kilograms: Double) throws {
    let data = Data(#"{"weight":{"value":\#(kilograms),"unit":"kilograms"}}"#.utf8)
    let original = try JSONDecoder().decode(GrowthMeasurement.self, from: data)
    var draft = GrowthDraft(original, units: .imperial)
    draft[.length].setText("20", .value, in: .imperial, locale: locale)
    #expect(draft.measurement.weight?.unit == .kilograms)
    #expect(draft.measurement.weight?.value == kilograms)
    #expect(draft.canSave(replacing: original))
    #expect(!draft.canSave())
  }

  @Test func unrepresentableConversionIdentifiesRecordedUnitInEditor() {
    let length = Length(value: .leastNonzeroMagnitude, unit: .centimeters)
    let field = GrowthField(.length, .length(length), hint: nil)
    let recorded = texts(field, .metric)[0]
    #expect(recorded != "0")
    #expect(texts(field, .imperial) == ["\(recorded) cm"])
    #expect(field.quantity == .length(length))
  }

  // MARK: Time

  @Test func fixedTimeStepsAcrossMidnightAndNeverPassesNow() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let midnight = Calendar.current.startOfDay(for: now) - 5 * 86_400
    let late = choose(midnight + 120, from: .now, openedWith: now, at: now)
    #expect(late.stepped(earlier: true, at: now) == .fixed(midnight - 180))
    #expect(choose(now + 60, from: .now, openedWith: now, at: now) == .fixed(now))
    let recent = GrowthTime.fixed(now - 120)
    #expect(recent.stepped(earlier: false, at: now) == .fixed(now))
    #expect(GrowthTime.fixed(now).stepped(earlier: false, at: now) == .fixed(now))
    #expect(late.date(at: now + 3600) == midnight + 120)
  }

  private func choose(
    _ date: Date, from time: GrowthTime, openedWith original: Date, at now: Date
  ) -> GrowthTime {
    time.choosing(date, openedWith: original, at: now, calendar: .current)
  }

  @Test func calendarKeepsTheSecondsOfAnUnchangedMinute() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let recorded = Date(timeIntervalSinceReferenceDate: 700_000_012.345)
    let minute = recorded - 5
    #expect(
      choose(minute, from: .fixed(recorded), openedWith: recorded, at: now) == .fixed(recorded))
    #expect(choose(now, from: .now, openedWith: now, at: now) == .now)

    // Away and back again.
    let other = choose(recorded - 86_400, from: .fixed(recorded), openedWith: recorded, at: now)
    #expect(other != .fixed(recorded))
    #expect(choose(minute, from: other, openedWith: recorded, at: now) == .fixed(recorded))
  }

  @Test func relativeTimeStaysWithinADay() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let limit = LogTimeSelection.offset(LogTimeOffset(minutes: LogTimeOffset.maximumMinutes))
    #expect(GrowthTime.recent(limit).date(at: now) == now - 86_400)
    #expect(GrowthTime.now.date(at: now) == now)
  }
}
