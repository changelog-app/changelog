import Core
import SwiftUI

enum GrowthUnits: String {
  case metric, imperial

  var weightUnit: WeightUnit { self == .metric ? .kilograms : .pounds }
  var lengthUnit: LengthUnit { self == .metric ? .centimeters : .inches }
}

struct GrowthDraft {
  var weight: GrowthField
  var length: GrowthField
  var head: GrowthField

  init(_ measurement: GrowthMeasurement = GrowthMeasurement()) {
    weight = GrowthField(weight: measurement.weight)
    length = GrowthField(length: measurement.length)
    head = GrowthField(length: measurement.headCircumference)
  }

  var hasInvalidField: Bool { weight.isInvalid || length.isInvalid || head.isInvalid }

  var measurement: GrowthMeasurement {
    GrowthMeasurement(weight: weight.weight, length: length.length, headCircumference: head.length)
  }
}

struct GrowthField {
  private var number: Double?
  private var units: GrowthUnits
  private let isWeight: Bool
  private var typedText: String?

  init(weight: Weight?) {
    number = weight?.value
    units = weight?.unit == .pounds ? .imperial : .metric
    isWeight = true
  }

  init(length: Length?) {
    number = length?.value
    units = length?.unit == .inches ? .imperial : .metric
    isWeight = false
  }

  var weight: Weight? { number.map { Weight(value: $0, unit: units.weightUnit) } }
  var length: Length? { number.map { Length(value: $0, unit: units.lengthUnit) } }
  var isInvalid: Bool { number == nil && !(typedText ?? "").isEmpty }

  func text(in displayUnits: GrowthUnits, locale: Locale) -> String {
    if let typedText, units == displayUnits || isInvalid { return typedText }
    let value =
      isWeight
      ? weight?.value(in: displayUnits.weightUnit)
      : length?.value(in: displayUnits.lengthUnit)
    guard let value else { return "" }
    return value.formatted(
      .number.locale(locale).grouping(.never).precision(.significantDigits(1...12)))
  }

  mutating func setText(_ text: String, units: GrowthUnits, locale: Locale) {
    // Only typing changes the raw quantity. Display conversions never feed back into storage.
    typedText = text
    self.units = units
    let parts = text.components(separatedBy: locale.decimalSeparator ?? ".")
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(text, format: .number.locale(locale), lenient: false),
      value.isFinite, value > 0
    else {
      number = nil
      return
    }
    number = value
  }
}

struct GrowthEntryFields: View {
  @Binding var draft: GrowthDraft
  @AppStorage("growthUnits") private var units = GrowthUnits.metric
  @Environment(\.locale) private var locale

  var body: some View {
    Picker("Units", selection: $units) {
      Text("Metric").tag(GrowthUnits.metric)
      Text("Imperial").tag(GrowthUnits.imperial)
    }
    .pickerStyle(.segmented)
    .disabled(draft.hasInvalidField)
    .accessibilityIdentifier("measurementUnits")
    field("Weight (\(units.weightUnit.symbol))", $draft.weight, id: "measurementWeight")
    field("Length (\(units.lengthUnit.symbol))", $draft.length, id: "measurementLength")
    field("Head circumference (\(units.lengthUnit.symbol))", $draft.head, id: "measurementHead")
  }

  private func field(_ title: String, _ field: Binding<GrowthField>, id: String) -> some View {
    let text = Binding {
      field.wrappedValue.text(in: units, locale: locale)
    } set: { value in
      field.wrappedValue.setText(value, units: units, locale: locale)
    }
    return VStack(alignment: .leading) {
      Text(title).font(.subheadline).accessibilityHidden(true)
      TextField("Optional", text: text)
        .keyboardType(.decimalPad)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
  }
}
