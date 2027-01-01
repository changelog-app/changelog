import Core
import Foundation

/// The amount in an open drawer: the exact volume, and the text while someone types it.
struct AmountDraft: Equatable {
  private(set) var unit: VolumeUnit
  /// Keeps the unit it came in: switching there and back gives the original.
  private var exact: Volume?
  private var typed: String?
  private let recorded: Volume?

  init(unit: VolumeUnit) {
    self.unit = unit
    recorded = nil
  }

  /// Starts with the last amount. Empty without one, or when it is over the limit.
  init(last: Volume?, unit: VolumeUnit) {
    self.init(unit: unit)
    guard let last, last.value > 0, last.value <= Double(SheetVolume.maximum(for: last.unit)),
      last.value(in: unit) <= Double(SheetVolume.maximum(for: unit))
    else { return }
    exact = last
  }

  init(recorded: Volume) {
    unit = recorded.unit
    exact = recorded
    self.recorded = recorded
  }

  /// In the shown unit, also over the limit.
  var volume: Volume? {
    exact.map { $0.unit == unit ? $0 : Volume(value: $0.value(in: unit), unit: unit) }
  }

  var isUnreadable: Bool { exact == nil && typed?.isEmpty == false }

  var validation: SheetVolume.Validation {
    guard !isUnreadable else { return .invalid }
    guard let volume else { return .empty }
    guard volume.value.isFinite, volume.value > 0 else { return .invalid }
    // An unchanged amount stays as recorded: above the limit too, and in its own unit whichever one is shown.
    if let recorded, exact == recorded { return .valid(recorded) }
    return volume.value <= Double(SheetVolume.maximum(for: unit))
      ? .valid(volume) : .tooLarge(volume)
  }

  /// A zero is on its way to "0.5" until the field is left.
  func hint(typing: Bool, locale: Locale) -> String? {
    if typing, let typed, SheetVolume.startsNumber(typed, locale: locale) { return nil }
    return validation.hint
  }

  func text(locale: Locale) -> String {
    typed ?? volume.map { AmountStep.number($0.value, locale: locale) } ?? ""
  }

  /// What VoiceOver says for the amount. Nothing while typing: the field inside speaks for itself.
  func spoken(typing: Bool, locale: Locale) -> String {
    guard !typing else { return "" }
    let text = text(locale: locale)
    guard let volume else { return text.isEmpty ? "Not set" : text }
    let name =
      volume.unit == .milliliters
      ? (volume.value == 1 ? "milliliter" : "milliliters")
      : (volume.value == 1 ? "fluid ounce" : "fluid ounces")
    return "\(text) \(name)"
  }

  mutating func setText(_ text: String, locale: Locale) {
    // A text field also writes its text back when it only gets focus.
    guard text != self.text(locale: locale) else { return }
    typed = text
    exact = SheetVolume.number(text, locale: locale).flatMap {
      $0 > 0 ? Volume(value: $0, unit: unit) : nil
    }
  }

  /// The typed text gives way to the tidy number. Unreadable text stays.
  mutating func finishTyping() {
    if !isUnreadable { typed = nil }
  }

  mutating func switchUnit(to unit: VolumeUnit) {
    guard !isUnreadable else { return }
    typed = nil
    self.unit = unit
  }

  func canStep(up increase: Bool) -> Bool {
    guard !isUnreadable else { return false }
    let value = volume?.value ?? 0
    return increase ? value < Double(SheetVolume.maximum(for: unit)) : value > 0
  }

  mutating func step(up increase: Bool) {
    guard canStep(up: increase) else { return }
    let step = SheetVolume.step(for: unit)
    let next = (volume?.value ?? 0) + (increase ? step : -step)
    let value = min(Double(SheetVolume.maximum(for: unit)), max(0, next))
    typed = nil
    // Repeated decimal steps leave binary dust, like 2.7 as 2.7000000000000002.
    exact = value > 0 ? Volume(value: (value * 1e9).rounded() / 1e9, unit: unit) : nil
  }
}
