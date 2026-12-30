import Core
import Foundation
import Testing

struct SheetVolumeTests {
  /// Only the region's own separator: "1.500" could mean two things.
  @Test(arguments: [
    ("en_US", "3.5", 3.5), ("en_US", "3,5", nil), ("de_DE", "3,5", 3.5), ("de_DE", "3.5", nil),
    ("de_DE", "3,", 3), ("de_DE", "1.500", nil), ("en_US", "1,500", nil), ("en_US", "", nil),
    ("en_US", ".", nil), ("en_US", "0", 0), ("en_US", "1.2.3", nil), ("en_US", "-3", nil),
  ])
  func typedNumber(region: String, text: String, value: Double?) {
    #expect(SheetVolume.number(text, locale: Locale(identifier: region)) == value)
  }

  @Test(arguments: [
    ("0", true), ("0,", true), (",", true), ("0,0", true), ("", false), ("0,5", false),
  ])
  func startOfANumber(text: String, expected: Bool) {
    #expect(SheetVolume.startsNumber(text, locale: Locale(identifier: "de_DE")) == expected)
  }

  @Test func legacyBottlePreservesUnchangedAmountOnly() {
    let locale = Locale(identifier: "en_US")
    let date = Date()
    let saved = Volume(value: 99999, unit: .milliliters)
    var draft = EntryDraft(
      TimelineEntry(id: UUID(), value: .bottle(date: date, amount: saved, milk: nil)))
    draft.milk = .formula
    #expect(draft.amount.validation.hint == nil)
    #expect(draft.replacement == .bottle(date: date, amount: saved, milk: .formula))
    draft.amount.switchUnit(to: .fluidOunces)
    #expect(draft.replacement == .bottle(date: date, amount: saved, milk: .formula))
    draft.amount.switchUnit(to: .milliliters)
    draft.amount.setText("99998", locale: locale)
    #expect(draft.amount.validation.hint == "Enter up to 500 mL, or leave it blank.")
    draft.amount.setText("120", locale: locale)
    #expect(draft.amount.validation.volume == Volume(value: 120, unit: .milliliters))
  }
}
