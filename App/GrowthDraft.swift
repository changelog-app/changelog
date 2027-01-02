import Core
import Foundation

struct GrowthDraft {
  private(set) var units: GrowthUnits
  private var fields: [TrendsGrowthField: GrowthField]

  init(
    _ measurement: GrowthMeasurement = GrowthMeasurement(),
    lastReadings: GrowthMeasurement = GrowthMeasurement(), units: GrowthUnits = .metric
  ) {
    self.units = units
    fields = Dictionary(
      uniqueKeysWithValues: TrendsGrowthField.allCases.map {
        ($0, GrowthField($0, measurement.quantity($0), hint: lastReadings.quantity($0)))
      })
  }

  /// The newest visible reading of each kind.
  static func lastReadings(in entries: [TimelineEntry]) -> GrowthMeasurement {
    var newest: [TrendsGrowthField: (date: Date, quantity: TrendsReading.Quantity)] = [:]
    for entry in entries {
      guard case .growth(let date, let measurement) = entry.value else { continue }
      for kind in TrendsGrowthField.allCases {
        guard let quantity = measurement.quantity(kind) else { continue }
        if let known = newest[kind], known.date >= date { continue }
        newest[kind] = (date, quantity)
      }
    }
    return GrowthMeasurement(
      weight: newest[.weight]?.quantity.weight, length: newest[.length]?.quantity.length,
      headCircumference: newest[.head]?.quantity.length)
  }

  subscript(kind: TrendsGrowthField) -> GrowthField {
    get { fields[kind] ?? GrowthField(kind, nil, hint: nil) }
    set { fields[kind] = newValue }
  }

  var hasInvalidField: Bool { fields.values.contains(where: \.isInvalid) }

  /// Set readings only.
  var measurement: GrowthMeasurement {
    GrowthMeasurement(
      weight: self[.weight].quantity?.weight, length: self[.length].quantity?.length,
      headCircumference: self[.head].quantity?.length)
  }

  func canSave(replacing original: GrowthMeasurement? = nil) -> Bool {
    !hasInvalidField && measurement.isValid(preserving: original)
  }

  mutating func switchUnits(to units: GrowthUnits) {
    guard !hasInvalidField else { return }
    for kind in TrendsGrowthField.allCases { self[kind].finishTyping() }
    self.units = units
  }
}

/// One measurement: unset with an optional hint, set, or text that needs correcting.
struct GrowthField {
  enum Part: Hashable { case value, pounds, ounces }

  enum Issue: Error, Equatable {
    case separators, decimals, wholePounds, ounces, number
  }

  private struct Input {
    var texts: [Part: String]
    /// The part that still comes from the last reading.
    var borrowed: Part?
  }

  static let maximumOunces = 15.9

  let kind: TrendsGrowthField
  let hint: TrendsReading.Quantity?
  private(set) var quantity: TrendsReading.Quantity?
  private(set) var issue: Issue?
  private(set) var issuePart: Part?
  private var input: Input?

  init(
    _ kind: TrendsGrowthField, _ quantity: TrendsReading.Quantity?, hint: TrendsReading.Quantity?
  ) {
    self.kind = kind
    self.quantity = quantity
    self.hint = hint
  }

  var isInvalid: Bool { issue != nil }
  var isSet: Bool { quantity != nil || isInvalid }

  func message(locale: Locale) -> String? {
    issue?.message(issuePart, kind: kind, locale: locale)
  }

  func parts(in units: GrowthUnits) -> [Part] {
    kind == .weight && units == .imperial ? [.pounds, .ounces] : [.value]
  }

  /// What the field holds. Empty while the row only shows its hint.
  func text(_ part: Part, in units: GrowthUnits, locale: Locale) -> String {
    if let input { return input.texts[part] ?? "" }
    return quantity?.entryText(part, in: units, locale: locale) ?? ""
  }

  /// What an empty field shows.
  func placeholder(_ part: Part, in units: GrowthUnits, locale: Locale) -> String {
    guard !isSet, let hint else { return 0.formatted(.number.locale(locale)) }
    return hint.entryText(part, in: units, locale: locale)
  }

  mutating func setText(_ text: String, _ part: Part, in units: GrowthUnits, locale: Locale) {
    // A text field also writes its text back when it only gets focus.
    guard text != self.text(part, in: units, locale: locale) else { return }
    let parts = parts(in: units)
    var input = self.input ?? shown(parts, in: units, locale: locale)
    if self.input == nil, quantity == nil, hint != nil {
      input.borrowed = parts.first { $0 != part }
    }
    input.texts[part] = text
    if input.borrowed == part { input.borrowed = nil }
    if parts.allSatisfy({ (input.texts[$0] ?? "").isEmpty || $0 == input.borrowed }) {
      clear()
    } else {
      read(input, parts, in: units, locale: locale)
    }
  }

  private func shown(_ parts: [Part], in units: GrowthUnits, locale: Locale) -> Input {
    let shown = quantity ?? hint
    let texts = parts.map { ($0, shown?.entryText($0, in: units, locale: locale) ?? "") }
    return Input(texts: Dictionary(uniqueKeysWithValues: texts))
  }

  private mutating func clear() {
    quantity = nil
    input = nil
    issue = nil
    issuePart = nil
  }

  /// The typed text gives way to the stored quantity. Text that needs correcting stays.
  mutating func finishTyping() {
    if !isInvalid { input = nil }
  }
}

extension GrowthField {
  func stepped(up increase: Bool, in units: GrowthUnits) -> TrendsReading.Quantity? {
    guard !isInvalid else { return nil }
    let step = step(in: units)
    let stored = (quantity ?? hint)?.canonical ?? 0
    let value = stored + (increase ? step : -step)
    // Rounding can leave a trace of the last step.
    guard value > step * 1e-6, value.isFinite, value != stored else { return nil }
    return kind == .weight
      ? .weight(Weight(value: value, unit: .grams))
      : .length(Length(value: value, unit: .centimeters))
  }

  mutating func step(up increase: Bool, in units: GrowthUnits) {
    guard let next = stepped(up: increase, in: units) else { return }
    clear()
    quantity = next
  }

  /// In grams or centimeters.
  private func step(in units: GrowthUnits) -> Double {
    switch (kind, units) {
    case (.weight, .metric): 50
    case (.weight, .imperial): Weight(value: 1.0 / 16, unit: .pounds).value(in: .grams)
    case (_, .metric): 0.5
    case (_, .imperial): Length(value: 0.25, unit: .inches).value(in: .centimeters)
    }
  }

  private mutating func read(
    _ input: Input, _ parts: [Part], in units: GrowthUnits, locale: Locale
  ) {
    clear()
    self.input = input
    var total = 0.0
    for part in parts {
      switch Self.parse(input.texts[part] ?? "", part, locale: locale) {
      case .success(let value): total += part == .ounces ? value / 16 : value
      case .failure(let problem):
        issue = problem
        issuePart = part
        return
      }
    }
    guard total > 0 else {
      issue = .number
      issuePart = parts.last
      return
    }
    quantity =
      kind == .weight
      ? .weight(Weight(value: total, unit: units.entryWeightUnit))
      : .length(Length(value: total, unit: units.lengthUnit))
  }

  private static func parse(
    _ text: String, _ part: Part, locale: Locale
  ) -> Result<Double, Issue> {
    guard !text.isEmpty else { return .success(0) }
    let pieces = text.components(separatedBy: locale.decimalSeparator ?? ".")
    guard pieces.count <= 2 else { return .failure(.separators) }
    guard pieces.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(text, format: .number.locale(locale), lenient: false),
      value.isFinite, part != .pounds || pieces.count == 1
    else { return .failure(part == .pounds ? .wholePounds : .number) }
    if part == .ounces {
      if pieces.count == 2, pieces[1].count > 1 { return .failure(.decimals) }
      if value > maximumOunces { return .failure(.ounces) }
    }
    return .success(value)
  }
}

extension GrowthField.Issue {
  func message(_ part: GrowthField.Part?, kind: TrendsGrowthField, locale: Locale) -> String {
    switch self {
    case .separators:
      let mark = locale.decimalSeparator == "," ? "comma" : "point"
      let name = part.flatMap(\.title) ?? kind.entryTitle
      return "Use one decimal \(mark) for \(name.lowercased())."
    case .decimals: return "Use one decimal place for ounces."
    case .wholePounds: return "Use a whole number for pounds."
    case .ounces:
      return "Use 0 to \(GrowthField.maximumOunces.formatted(.number.locale(locale))) ounces."
    case .number: return "Enter a number greater than zero, or leave it blank."
    }
  }
}

extension GrowthField.Part {
  var title: String? {
    switch self {
    case .value: nil
    case .pounds: "Pounds"
    case .ounces: "Ounces"
    }
  }
}

extension TrendsGrowthField {
  var entryTitle: String { self == .head ? "Head circumference" : title }
}

extension GrowthMeasurement {
  func quantity(_ kind: TrendsGrowthField) -> TrendsReading.Quantity? {
    switch kind {
    case .weight: weight.map { .weight($0) }
    case .length: length.map { .length($0) }
    case .head: headCircumference.map { .length($0) }
    }
  }
}

extension TrendsReading.Quantity {
  var weight: Weight? { if case .weight(let weight) = self { weight } else { nil } }
  var length: Length? { if case .length(let length) = self { length } else { nil } }

  func spokenEntry(in units: GrowthUnits, locale: Locale) -> String {
    switch self {
    case .weight(let weight): units.entryText(weight, spoken: true, locale: locale)
    case .length(let length): units.text(length, spoken: true, locale: locale)
    }
  }

  fileprivate var canonical: Double {
    switch self {
    case .weight(let weight): weight.value(in: .grams)
    case .length(let length): length.value(in: .centimeters)
    }
  }

  fileprivate func entryText(
    _ part: GrowthField.Part, in units: GrowthUnits, locale: Locale
  ) -> String {
    switch self {
    case .length(let length): return units.text(length, includeUnit: false, locale: locale)
    case .weight(let weight):
      let split = part == .value ? nil : PoundsAndOunces(weight)
      switch part {
      case .ounces: return split?.ounceText(locale: locale) ?? ""
      case .pounds, .value:
        // A weight too small or too large to split keeps its number in the first field.
        return split?.poundText(locale: locale)
          ?? units.entryText(weight, includeUnit: false, locale: locale)
      }
    }
  }
}

/// When a measurement was taken: near now like any other entry, or at a fixed earlier time.
enum GrowthTime: Equatable {
  case recent(LogTimeSelection)
  case fixed(Date)

  static let now = Self.recent(.now)

  /// The calendar shows minutes. The one it opened with keeps its recorded seconds.
  func choosing(
    _ date: Date, openedWith original: Date, at now: Date, calendar: Calendar
  ) -> Self {
    let isOriginal = { calendar.isDate($0, equalTo: original, toGranularity: .minute) }
    guard isOriginal(date) else {
      return .fixed(min(calendar.dateInterval(of: .minute, for: date)?.start ?? date, now))
    }
    return isOriginal(self.date(at: now)) ? self : .fixed(min(original, now))
  }

  func date(at now: Date) -> Date {
    switch self {
    case .recent(let selection): selection.date(at: now)
    case .fixed(let date): date
    }
  }

  /// "Today", "Yesterday" or the weekday with month and day, by calendar day and never with a year.
  /// `DateFormatter` has relative days too, but reads the real clock.
  static func day(
    of date: Date, at now: Date, calendar: Calendar, locale: Locale, spoken: Bool = false
  ) -> String {
    for daysAgo in 0...1 {
      guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now),
        calendar.isDate(date, inSameDayAs: day)
      else { continue }
      let formatter = RelativeDateTimeFormatter()
      formatter.calendar = calendar
      formatter.locale = locale
      formatter.dateTimeStyle = .named
      formatter.formattingContext = .beginningOfSentence
      return formatter.localizedString(from: DateComponents(day: -daysAgo))
    }
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    return date.formatted(
      spoken
        ? style.weekday(.wide).month(.wide).day()
        : style.weekday(.abbreviated).month(.abbreviated).day())
  }

  /// A fixed time only: `LogTimeStepper` steps a recent one.
  func stepped(earlier: Bool, at now: Date) -> Self {
    guard case .fixed(let date) = self, earlier || date < now else { return self }
    let step = TimeInterval(LogTimeOffset.stepMinutes * 60)
    return .fixed(earlier ? date - step : min(date + step, now))
  }
}
