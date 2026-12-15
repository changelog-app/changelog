import Core
import Foundation
import Testing

struct EntryLogTitleTests {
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
}
