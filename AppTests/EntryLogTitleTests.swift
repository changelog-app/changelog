import Core
import Foundation
import Testing

struct EntryLogTitleTests {
  @Test func shortNursingEntryUsesSubMinuteDuration() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let entry = Entry.nursing(start: start, end: start.addingTimeInterval(59), side: .left)
    #expect(entry.logTitle(in: .milliliters) == "Nursing, left, under 1 min")
  }

  @Test func historicalAmountsFollowCurrentUnitInVisualAndSpokenTitles() {
    let date = Date(timeIntervalSinceReferenceDate: 0)
    let bottle = Entry.bottle(
      date: date, amount: Volume(value: 120, unit: .milliliters), milk: .formula)
    #expect(bottle.logTitle(in: .fluidOunces) == "Bottle, \(4.06.formatted()) fl oz formula")
    #expect(bottle.logTitle(in: .milliliters) == "Bottle, \(120.formatted()) mL formula")

    let pump = Entry.pump(end: date, amount: Volume(value: 1, unit: .fluidOunces), duration: nil)
    #expect(
      pump.logTitle(in: .milliliters, spoken: true) == "Pump, \(29.6.formatted()) milliliters")
    #expect(pump.logTitle(in: .fluidOunces, spoken: true) == "Pump, \(1.formatted()) fluid ounce")
  }

  @Test func metricMeasurementUsesImperialDisplayUnits() {
    let entry = Entry.growth(
      date: Date(timeIntervalSinceReferenceDate: 0),
      measurement: GrowthMeasurement(
        weight: Weight(value: 4.5359237, unit: .kilograms),
        length: Length(value: 50.8, unit: .centimeters)))
    #expect(
      entry.logTitle(in: .milliliters, growthUnits: .imperial)
        == "Weight \(10.formatted()) lb, Length \(20.formatted()) in")
  }

  @Test func imperialMeasurementKeepsRecordedWeight() {
    let entry = Entry.growth(
      date: Date(timeIntervalSinceReferenceDate: 0),
      measurement: GrowthMeasurement(weight: Weight(value: 8.5, unit: .pounds)))
    #expect(
      entry.logTitle(in: .milliliters, growthUnits: .imperial) == "Weight \(8.5.formatted()) lb")
  }
}
