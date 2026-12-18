import Core
import Foundation
import Testing

struct GrowthFieldTests {
  @Test func editingLengthKeepsUnchangedValuesAcrossUnitSwitches() {
    let locale = Locale(identifier: "en_US")
    let original = GrowthMeasurement(
      weight: Weight(value: 4.21234567, unit: .kilograms),
      headCircumference: Length(value: 34.1234, unit: .centimeters))
    var draft = GrowthDraft(original)

    #expect(draft.weight.text(in: .metric, locale: locale) == "4.21")
    #expect(draft.weight.text(in: .imperial, locale: locale) == "9.29")
    draft.length.setText("9.5", units: .imperial, locale: locale)
    #expect(draft.length.text(in: .metric, locale: locale) == "24.13")
    #expect(
      draft.measurement
        == GrowthMeasurement(
          weight: original.weight, length: Length(value: 9.5, unit: .inches),
          headCircumference: original.headCircumference))
  }

  @Test(arguments: [4.2, 1e306])
  func lengthOnlyEditKeepsDecodedLegacyWeight(kilograms: Double) throws {
    let data = Data(#"{"weight":{"value":\#(kilograms),"unit":"kilograms"}}"#.utf8)
    let original = try JSONDecoder().decode(GrowthMeasurement.self, from: data)
    var draft = GrowthDraft(original)
    draft.length.setText("52", units: .metric, locale: Locale(identifier: "en_US"))
    #expect(draft.measurement.weight?.unit == .kilograms)
    #expect(draft.measurement.weight?.value == kilograms)
    #expect(draft.measurement.isValid(preserving: original))
    #expect(!draft.measurement.isValid)
  }

  @Test func unrepresentableConversionIdentifiesRecordedUnitInEditor() {
    let length = Length(value: .leastNonzeroMagnitude, unit: .centimeters)
    let field = GrowthField(length: length)
    let locale = Locale(identifier: "en_US")
    let recorded = field.text(in: .metric, locale: locale)
    #expect(recorded != "0")
    #expect(field.text(in: .imperial, locale: locale) == "\(recorded) cm")
    #expect(field.length == length)
  }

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
