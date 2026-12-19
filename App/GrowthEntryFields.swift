import Core
import SwiftUI

struct GrowthDraft {
  var inputUnits: GrowthUnits?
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
  private enum Quantity {
    case weight(Weight?)
    case length(Length?)
  }
  private var quantity: Quantity
  private var input: (text: String, units: GrowthUnits)?

  init(weight: Weight?) {
    quantity = .weight(weight)
  }

  init(length: Length?) {
    quantity = .length(length)
  }

  var weight: Weight? {
    if case .weight(let weight) = quantity { return weight }
    return nil
  }

  var length: Length? {
    if case .length(let length) = quantity { return length }
    return nil
  }

  var isInvalid: Bool { weight == nil && length == nil && !(input?.text ?? "").isEmpty }

  func text(in displayUnits: GrowthUnits, locale: Locale) -> String {
    if let input, input.units == displayUnits || isInvalid { return input.text }
    switch quantity {
    case .weight(let weight):
      return weight.map { displayUnits.text($0, includeUnit: false, locale: locale) } ?? ""
    case .length(let length):
      return length.map { displayUnits.text($0, includeUnit: false, locale: locale) } ?? ""
    }
  }

  mutating func setText(_ text: String, units: GrowthUnits, locale: Locale) {
    input = (text, units)
    let value = Self.parse(text, locale: locale)
    switch quantity {
    case .weight: quantity = .weight(value.map { Weight(value: $0, unit: units.weightUnit) })
    case .length: quantity = .length(value.map { Length(value: $0, unit: units.lengthUnit) })
    }
  }

  private static func parse(_ text: String, locale: Locale) -> Double? {
    let parts = text.components(separatedBy: locale.decimalSeparator ?? ".")
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(text, format: .number.locale(locale), lenient: false),
      value.isFinite, value > 0
    else {
      return nil
    }
    return value
  }
}

struct GrowthUnitPicker: View {
  let title: LocalizedStringKey
  @Binding var units: GrowthUnits

  var body: some View {
    Picker(title, selection: $units) {
      Text("Metric").tag(GrowthUnits.metric)
      Text("Imperial").tag(GrowthUnits.imperial)
    }
    .pickerStyle(.segmented)
  }
}

struct GrowthEntryFields: View {
  @Binding var draft: GrowthDraft
  var preferences = SettingsPreferences()
  @Environment(\.locale) private var locale

  private var units: GrowthUnits { draft.inputUnits ?? preferences.growthUnits }

  var body: some View {
    GrowthUnitPicker(
      title: "Entry units", units: Binding(get: { units }, set: { draft.inputUnits = $0 })
    )
    .disabled(draft.hasInvalidField)
    .accessibilityIdentifier("measurementUnits")
    .onAppear {
      if draft.inputUnits == nil { draft.inputUnits = preferences.growthUnits }
    }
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
