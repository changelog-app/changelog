import Core
import Foundation
import Testing

struct AmountDraftTests {
  private let locale = Locale(identifier: "en_US")
  private static let last = Volume(value: 120, unit: .milliliters)

  private func milliliters(_ value: Double) -> Volume { Volume(value: value, unit: .milliliters) }

  private func typed(_ text: String, over last: Volume? = last) -> AmountDraft {
    var draft = AmountDraft(last: last, unit: .milliliters)
    draft.setText(text, locale: locale)
    return draft
  }

  // MARK: Ways out

  @Test func typedValueCountsAtOnceAndAfterLeaving() {
    var draft = typed("95")
    #expect(draft.validation.volume == milliliters(95))
    draft.finishTyping()
    #expect(draft.validation.volume == milliliters(95))
    #expect(draft.text(locale: locale) == "95")
  }

  @Test(arguments: [(true, 105.0), (false, 85.0)])
  func stepsStartAtTheTypedValue(increase: Bool, expected: Double) {
    var draft = typed("95")
    draft.step(up: increase)
    #expect(draft.validation.volume == milliliters(expected))
    #expect(draft.text(locale: locale) == AmountStep.number(expected, locale: locale))
  }

  @Test func focusAloneChangesNothing() {
    let exact = Volume(value: 118.294118, unit: .milliliters)
    var draft = AmountDraft(recorded: exact)
    #expect(draft.text(locale: locale) == "118.29")
    draft.setText("118.29", locale: locale)
    draft.finishTyping()
    #expect(draft == AmountDraft(recorded: exact))
    #expect(draft.validation == .valid(exact))
  }

  @Test func aNumberOnItsWayAlreadyCounts() {
    let german = Locale(identifier: "de_DE")
    var draft = AmountDraft(unit: .fluidOunces)
    draft.setText("3,", locale: german)
    #expect(draft.validation.volume?.value == 3)
    #expect(draft.text(locale: german) == "3,")
    draft.setText("3,5", locale: german)
    draft.finishTyping()
    #expect(draft.validation.volume?.value == 3.5)
    #expect(draft.text(locale: german) == "3,5")
  }

  /// The field inside speaks while someone types: an empty value is no lost amount.
  @Test(arguments: [
    (VolumeUnit.milliliters, "75", 75.0, "75 milliliters"), (.milliliters, "1", 1, "1 milliliter"),
    (.fluidOunces, "2.5", 2.5, "2.5 fluid ounces"), (.fluidOunces, "3.", 3, "3 fluid ounces"),
    (.fluidOunces, "1", 1, "1 fluid ounce"),
  ])
  func typedAmountCountsWhileItsSpokenValueIsEmpty(
    unit: VolumeUnit, text: String, value: Double, spoken: String
  ) {
    var draft = AmountDraft(last: Self.last, unit: unit)
    draft.setText(text, locale: locale)
    #expect(draft.validation.volume == Volume(value: value, unit: unit))
    #expect(draft.spoken(typing: true, locale: locale).isEmpty)
    draft.finishTyping()
    #expect(draft.spoken(typing: false, locale: locale) == spoken)
  }

  @Test func anAmountWithoutANumberIsSpokenAsItStands() {
    #expect(AmountDraft(unit: .milliliters).spoken(typing: false, locale: locale) == "Not set")
    #expect(typed("1.2.3").spoken(typing: false, locale: locale) == "1.2.3")
  }

  // MARK: Units

  @Test func unitSwitchConvertsWhatIsTypedAndBack() throws {
    var draft = typed("95")
    draft.switchUnit(to: .fluidOunces)
    let ounces = try #require(draft.validation.volume)
    #expect(ounces.unit == .fluidOunces)
    #expect(abs(ounces.value - 3.2123) < 0.0001)
    #expect(draft.text(locale: locale) == "3.21")
    draft.switchUnit(to: .milliliters)
    #expect(draft.validation.volume == milliliters(95))
  }

  @Test func onlyReadableTextConverts() {
    var tooLarge = typed("900")
    tooLarge.switchUnit(to: .fluidOunces)
    #expect(tooLarge.unit == .fluidOunces)
    #expect(tooLarge.validation.hint == "Enter up to 16 fl oz, or leave it blank.")

    var unreadable = typed("1.2.3")
    unreadable.switchUnit(to: .fluidOunces)
    #expect(unreadable.unit == .milliliters)
    #expect(unreadable.text(locale: locale) == "1.2.3")

    var empty = typed("")
    empty.switchUnit(to: .fluidOunces)
    #expect(empty.unit == .fluidOunces)
  }

  // MARK: Wrong and empty

  @Test func emptiedAmountIsNotSet() {
    var draft = typed("")
    #expect(draft.validation == .empty)
    #expect(!draft.canStep(up: false))
    draft.finishTyping()
    #expect(draft.text(locale: locale).isEmpty)
    draft.step(up: true)
    #expect(draft.validation.volume == milliliters(10))
  }

  @Test(arguments: ["1.2.3", "3,5", "-1", "0"])
  func unreadableTextStaysAndStopsTheButtons(text: String) {
    var draft = typed(text)
    let hint = "Enter an amount greater than zero, or leave it blank."
    draft.finishTyping()
    #expect(draft.text(locale: locale) == text)
    #expect(draft.validation == .invalid)
    #expect(draft.hint(typing: false, locale: locale) == hint)
    #expect(draft.hint(typing: true, locale: locale) == (text == "0" ? nil : hint))
    #expect(!draft.canStep(up: true))
    #expect(!draft.canStep(up: false))
    draft.step(up: true)
    #expect(draft.text(locale: locale) == text)
  }

  @Test(arguments: [
    (VolumeUnit.milliliters, "500", "500.1", 500.0), (.fluidOunces, "16", "16.1", 16.0),
  ])
  func limit(unit: VolumeUnit, highest: String, above: String, maximum: Double) {
    var draft = AmountDraft(unit: unit)
    draft.setText(highest, locale: locale)
    #expect(draft.validation == .valid(Volume(value: maximum, unit: unit)))
    #expect(!draft.canStep(up: true))
    draft.setText(above, locale: locale)
    #expect(draft.validation.volume == nil)
    #expect(draft.hint(typing: true, locale: locale)?.hasPrefix("Enter up to") == true)
    draft.step(up: false)
    #expect(draft.validation.volume != nil)
  }

  // MARK: Starting values

  @Test(arguments: [
    (Volume?.none, VolumeUnit.milliliters, ""),
    (Volume(value: 110, unit: .milliliters), .milliliters, "110"),
    (Volume(value: 500, unit: .milliliters), .milliliters, "500"),
    (Volume(value: 500, unit: .milliliters), .fluidOunces, ""),
    (Volume(value: 120, unit: .milliliters), .fluidOunces, "4.06"),
    (Volume(value: 99999, unit: .milliliters), .milliliters, ""),
  ])
  func startsWithTheLastAmount(last: Volume?, unit: VolumeUnit, expected: String) {
    #expect(AmountDraft(last: last, unit: unit).text(locale: locale) == expected)
  }
}
