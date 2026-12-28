import Core
import Foundation
import Testing

struct SheetVolumeTests {
  let locale = Locale(identifier: "en_US")

  @Test(arguments: [
    (VolumeUnit.milliliters, "500", "500.1", 500.0, 500.1),
    (VolumeUnit.fluidOunces, "16", "16.1", 16.0, 16.1),
  ])
  func typedLimit(unit: VolumeUnit, limit: String, above: String, maximum: Double, excess: Double) {
    #expect(
      SheetVolume.parse(limit, unit: unit, locale: locale)
        == .valid(Volume(value: maximum, unit: unit)))
    #expect(
      SheetVolume.parse(above, unit: unit, locale: locale)
        == .tooLarge(Volume(value: excess, unit: unit)))
  }

  @Test func optionalAndMalformedAmounts() {
    #expect(SheetVolume.parse("", unit: .milliliters, locale: locale) == .empty)
    for text in ["0", "1.2.3"] {
      #expect(SheetVolume.parse(text, unit: .milliliters, locale: locale) == .invalid)
    }
  }

  @Test(arguments: [
    (Volume?.none, VolumeUnit.milliliters, ""),
    (Volume(value: 110, unit: .milliliters), .milliliters, "110"),
    (Volume(value: 500, unit: .milliliters), .milliliters, "500"),
    (Volume(value: 500, unit: .milliliters), .fluidOunces, ""),
    (Volume(value: 99999, unit: .milliliters), .milliliters, ""),
  ])
  func startingText(last: Volume?, unit: VolumeUnit, expected: String) {
    #expect(SheetVolume.startingText(last, in: unit, locale: locale) == expected)
  }

  @Test(arguments: ["75", "1.2.3"])
  func startingTextKeepsTypedAmount(typed: String) {
    let last = Volume(value: 110, unit: .milliliters)
    #expect(
      SheetVolume.startingText(last, in: .milliliters, locale: locale, typed: typed) == typed)
  }

  @Test func startingTextConvertsToSelectedUnit() throws {
    let last = Volume(value: 120, unit: .milliliters)
    let text = SheetVolume.startingText(last, in: .fluidOunces, locale: locale)
    let volume = try #require(SheetVolume.parse(text, unit: .fluidOunces, locale: locale).volume)
    #expect(abs(volume.value - 4.0576) < 0.0001)
    #expect(volume.unit == .fluidOunces)
  }

  @Test func convertedAmountOverLimitShowsHint() {
    let converted = SheetVolume.text(
      Volume(value: 500, unit: .milliliters), in: .fluidOunces, locale: locale)
    #expect(
      SheetVolume.parse(converted, unit: .fluidOunces, locale: locale).hint
        == "Enter up to 16 fl oz, or leave it blank.")
  }

  @Test func legacyBottlePreservesUnchangedAmountOnly() {
    let date = Date()
    let saved = Volume(value: 99999, unit: .milliliters)
    var draft = EntryDraft(.bottle(date: date, amount: saved, milk: nil))
    draft.milk = .formula
    #expect(draft.amountValidation.hint == nil)
    #expect(draft.replacement == .bottle(date: date, amount: saved, milk: .formula))
    draft.amount = "99998"
    #expect(draft.amountValidation.hint == "Enter up to 500 mL, or leave it blank.")
    draft.amount = "120"
    #expect(draft.amountValidation.volume == Volume(value: 120, unit: .milliliters))
  }
}
