import Core
import SwiftUI
import UIKit

struct CareTimesRow<Feed: View, Diaper: View>: View {
  @ViewBuilder let feed: () -> Feed
  @ViewBuilder let diaper: () -> Diaper

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      feed().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      diaper().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// The one layout a time gets, picked from measured text widths: the first size that fits the full time, else whole
/// hours.
/// iOS draws every minute of the next three hours in light and dark, so each layout SwiftUI has to try slows
/// every new entry (#570).
@MainActor
struct CareTimeFit: Equatable {
  /// Small's half needs this for `2h 21m`.
  static let smaller: CGFloat = 0.78
  static let suffixGap: CGFloat = 4

  let value: String
  let points: CGFloat
  let showsSuffix: Bool

  /// `sizes` run from largest to smallest.
  init(
    _ forms: [String], sizes: [CGFloat], room: CGFloat, suffixWidth: CGFloat? = nil,
    boldText: Bool = false
  ) {
    let spare = suffixWidth.map {
      room - Self.width(forms[0], sizes[0], boldText: boldText) - Self.suffixGap - $0
    }
    showsSuffix = (spare ?? -1) >= 0
    for form in forms {
      if let size = sizes.first(where: { Self.width(form, $0, boldText: boldText) <= room }) {
        (value, points) = (form, size)
        return
      }
    }
    (value, points) = (forms[forms.count - 1], sizes[sizes.count - 1])
  }

  /// Bold digits, half-size units and a half-size space, as `CareTimeValue` draws them. SwiftUI draws bold as black
  /// when Bold Text is on.
  static func width(_ value: String, _ points: CGFloat, boldText: Bool = false) -> CGFloat {
    let small = points * Pebble.Widget.hero.unitScale
    let weight: UIFont.Weight = boldText ? .black : .bold
    return value.reduce(0) { sum, character in
      // Tabular digits: every digit is as wide as 0.
      sum
        + (character.isNumber
          ? width("0", points, weight) : width(String(character), small, weight))
    }
  }

  private struct Key: Hashable {
    let text: String
    let points: CGFloat
    let weight: UIFont.Weight
  }

  /// Each text and size is measured once, not once per picture.
  private static var widths: [Key: CGFloat] = [:]

  static func width(_ text: String, _ points: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
    let key = Key(text: text, points: points, weight: weight)
    if let width = widths[key] { return width }
    let font = UIFont.monospacedDigitSystemFont(ofSize: points, weight: weight)
    let rounded = font.fontDescriptor.withDesign(.rounded).map {
      UIFont(descriptor: $0, size: points)
    }
    let width = (text as NSString).size(withAttributes: [.font: rounded ?? font]).width
    widths[key] = width
    return width
  }
}

struct CareTimeValue: View {
  let date: Date?
  let now: Date
  let active: Bool
  let sizes: [CGFloat]
  /// Width left for text in this half.
  let room: CGFloat
  let statusFont: Font
  var wrapsStatus = false
  var suffix: String?
  var suffixColor = Color.secondary
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.legibilityWeight) private var legibilityWeight

  var body: some View {
    if let date, date <= now {
      let forms = DayLineWindow.heroForms(since: date, now: now, running: active)
      if forms[0] == "just now" {
        status(Text("just now"))
      } else {
        duration(
          CareTimeFit(
            forms, sizes: sizes, room: room, suffixWidth: suffixWidth,
            boldText: legibilityWeight == .bold))
      }
    } else if let date {
      status(Text(date, format: .dateTime.hour().minute()))
    } else {
      status(Text("Not logged"))
    }
  }

  private var suffixWidth: CGFloat? {
    suffix.map {
      let traits = UITraitCollection(preferredContentSizeCategory: .init(typeSize))
      let points = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).pointSize
      return CareTimeFit.width($0, points, legibilityWeight == .bold ? .bold : .medium)
    }
  }

  private func status(_ text: Text) -> some View {
    text.font(statusFont)
      .lineLimit(wrapsStatus ? 2 : 1)
      .minimumScaleFactor(0.1)
  }

  /// Already sized to fit. It can still shrink, so a value is never cut off.
  @ViewBuilder private func duration(_ fit: CareTimeFit) -> some View {
    let text = Self.text(fit.value, fit.points).minimumScaleFactor(0.1).lineLimit(1)
    if fit.showsSuffix, let suffix {
      HStack(alignment: .firstTextBaseline, spacing: CareTimeFit.suffixGap) {
        text
        Text(suffix).font(.footnote.weight(.medium)).foregroundStyle(suffixColor).lineLimit(1)
          .minimumScaleFactor(0.5)
      }
    } else {
      text
    }
  }

  static func text(_ value: String, _ points: CGFloat) -> Text {
    let unit = Font.system(
      size: points * Pebble.Widget.hero.unitScale, weight: .bold, design: .rounded)
    let parts = value.split(separator: " ").map { part in
      let digits = Text(String(part.dropLast()))
        .font(.system(size: points, weight: .bold, design: .rounded))
      return Text("\(digits)\(Text(String(part.suffix(1))).font(unit))")
    }
    return parts.count == 2 ? Text("\(parts[0])\(Text(" ").font(unit))\(parts[1])") : parts[0]
  }
}
