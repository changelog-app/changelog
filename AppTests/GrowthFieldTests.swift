import Core
import Foundation
import Testing

struct GrowthFieldTests {
  @Test(arguments: [("en_US", "3.5"), ("de_DE", "3,5")])
  func weightAcceptsLocaleDecimalSeparator(localeID: String, input: String) {
    let locale = Locale(identifier: localeID)
    var field = GrowthField(weight: nil)

    field.setText(input, units: .imperial, locale: locale)
    #expect(field.weight == Weight(value: 3.5, unit: .pounds))
    #expect(!field.isInvalid)
    #expect(field.text(in: .imperial, locale: locale) == input)
  }

  @Test(arguments: ["3.5", "0", "-1", "1,2,3"])
  func weightRejectsInvalidInput(input: String) {
    var field = GrowthField(weight: nil)
    field.setText(input, units: .imperial, locale: Locale(identifier: "de_DE"))
    #expect(field.weight == nil)
    #expect(field.isInvalid)
  }
}
