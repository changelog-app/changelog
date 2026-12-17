import Core
import Foundation
import Testing

struct GrowthFieldTests {
  @Test func weightAcceptsLocaleDecimalSeparatorButNotGrouping() {
    let locale = Locale(identifier: "de_DE")
    var field = GrowthField(weight: nil)

    field.setText("4,5", units: .imperial, locale: locale)
    #expect(field.weight == Weight(value: 4.5, unit: .pounds))
    #expect(!field.isInvalid)

    field.setText("4.500", units: .imperial, locale: locale)
    #expect(field.weight == nil)
    #expect(field.isInvalid)
  }
}
