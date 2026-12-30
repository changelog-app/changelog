import Core
import Foundation

/// Why a shortcut can't be stored, and in which row.
struct ShortcutIssue: Equatable {
  let index: Int
  let text: String
}

/// The three bottle amounts while someone edits them. Stored together, never per key press.
struct BottleShortcutDraft {
  let unit: VolumeUnit
  private(set) var texts: [String]
  private var saved: [Double]?
  private var edited = 0

  private var maximum: Int { SheetVolume.maximum(for: unit) }

  init(stored: String, unit: VolumeUnit, locale: Locale) {
    self.unit = unit
    let ring = BottleAmountRing(
      last: nil, unit: unit, maximum: SheetVolume.maximum(for: unit), stored: stored)
    texts = ring.values.map { value in
      value.map { SheetVolume.text(Volume(value: $0, unit: unit), in: unit, locale: locale) } ?? ""
    }
    saved = values(locale: locale)
  }

  mutating func setText(_ text: String, at index: Int) {
    guard texts[index] != text else { return }
    texts[index] = text
    edited = index
  }

  /// What to store when a field is left or the page closes. Nothing when unchanged or not valid.
  mutating func leave(locale: Locale) -> [Double]? {
    guard let values = values(locale: locale), values != saved else { return nil }
    saved = values
    return values
  }

  /// `typing` is the row with the keyboard: there only what more digits can't fix.
  func issue(typing: Int?, locale: Locale) -> ShortcutIssue? {
    for index in texts.indices {
      if let text = wrong(texts[index], typing: typing == index, locale: locale) {
        return ShortcutIssue(index: index, text: text)
      }
    }
    guard typing == nil, values(locale: locale) == nil else { return nil }
    return ShortcutIssue(index: edited, text: "Enter three different amounts.")
  }

  private func wrong(_ text: String, typing: Bool, locale: Locale) -> String? {
    if text.isEmpty || SheetVolume.startsNumber(text, locale: locale) {
      return typing ? nil : "Enter an amount greater than zero."
    }
    let format =
      unit == .milliliters ? "Use whole milliliters." : "Use a number with up to one decimal place."
    guard let value = SheetVolume.number(text, locale: locale) else { return format }
    if value > Double(maximum) { return "Enter up to \(maximum) \(unit.displayName)." }
    let scale = unit == .milliliters ? 1.0 : 10.0
    return value == (value * scale).rounded() / scale ? nil : format
  }

  private func values(locale: Locale) -> [Double]? {
    BottleAmountRing.customValues(
      texts.compactMap { SheetVolume.number($0, locale: locale) }, unit: unit, maximum: maximum)
  }
}

/// Custom minutes typed into the row of one time shortcut.
struct TimeShortcutDraft: Equatable {
  /// The shortcut, by its stored minutes: rows change places when one is stored.
  let shortcut: Int
  var text: String

  init(_ shortcut: Int) {
    self.shortcut = shortcut
    text = String(shortcut)
  }

  /// `draft` stays only to show what is wrong.
  static func leave(_ draft: inout Self?, stored: [Int]) -> (old: Int, new: Int)? {
    guard let left = draft else { return nil }
    guard !left.text.isEmpty else {
      draft = nil
      return nil
    }
    guard left.issue(typing: false, stored: stored) == nil, let minutes = Int(left.text) else {
      return nil
    }
    draft = nil
    return minutes == left.shortcut ? nil : (left.shortcut, minutes)
  }

  func issue(typing: Bool, stored: [Int]) -> String? {
    if text.isEmpty { return nil }
    let minutes = Int(text)
    if typing, minutes == 0 { return nil }
    guard let minutes, TimeShortcutPreferences.allowedMinutes.contains(minutes) else {
      return "Enter 1 to 120 minutes."
    }
    // The 1 of 15 may be another shortcut.
    guard !typing, minutes != shortcut, stored.contains(minutes) else { return nil }
    return "Another shortcut already uses \(DurationText.spoken(minutes: minutes))."
  }
}
