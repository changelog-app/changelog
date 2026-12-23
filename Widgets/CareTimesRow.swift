import Core
import SwiftUI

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

struct CareTimeValue: View {
  let date: Date?
  let now: Date
  let active: Bool
  let size: CGFloat
  let statusFont: Font
  var wrapsStatus = false
  var suffix: Text?

  var body: some View {
    if let date, date <= now {
      let forms = DayLineWindow.heroForms(since: date, now: now, running: active)
      if forms[0] == "just now" {
        status(Text("just now"))
      } else {
        duration(forms)
      }
    } else if let date {
      status(Text(date, format: .dateTime.hour().minute()))
    } else {
      status(Text("Not logged"))
    }
  }

  private func status(_ text: Text) -> some View {
    text.font(statusFont)
      .lineLimit(wrapsStatus ? 2 : 1)
      .minimumScaleFactor(0.1)
  }

  private func duration(_ forms: [String]) -> some View {
    let hasHours = forms.count > 1
    return CareDurationLayout(hasHours: hasHours) {
      duration(forms[0], size)
        .minimumScaleFactor(hasHours ? CareDurationLayout.minimumScale : 0.1)
      if hasHours {
        duration(forms[1], size).minimumScaleFactor(0.1)
      }
      if let suffix { suffix }
    }
    .lineLimit(1)
    .clipped()
  }

  private func duration(_ value: String, _ points: CGFloat) -> Text {
    let parts = value.split(separator: " ")
    let first = part(parts[0], points)
    return parts.count == 2 ? Text("\(first) \(part(parts[1], points))") : first
  }

  private func part(_ value: Substring, _ points: CGFloat) -> Text {
    let digits = Text(String(value.dropLast()))
      .font(.system(size: points, weight: .bold, design: .rounded))
    let unit = Text(String(value.suffix(1)))
      .font(.system(size: points * Pebble.Widget.hero.unitScale, weight: .bold, design: .rounded))
    return Text("\(digits)\(unit)")
  }
}

private struct CareDurationLayout: Layout {
  static let minimumScale: CGFloat = 0.78
  private static let suffixGap: CGFloat = 4
  let hasHours: Bool

  struct Fit {
    let index: Int
    let width: CGFloat
    let digits: ViewDimensions
    var suffix: ViewDimensions?

    var baseline: CGFloat {
      max(digits[.firstTextBaseline], suffix?[.firstTextBaseline] ?? 0)
    }

    var size: CGSize {
      let descent = max(
        digits.height - digits[.firstTextBaseline],
        suffix.map { $0.height - $0[.firstTextBaseline] } ?? 0)
      let suffixWidth = suffix.map { CareDurationLayout.suffixGap + $0.width } ?? 0
      return CGSize(width: digits.width + suffixWidth, height: baseline + descent)
    }
  }

  struct Cache {
    let ideal: [ViewDimensions]
    var width: CGFloat?
    var fit: Fit?
  }

  func makeCache(subviews: Subviews) -> Cache {
    Cache(ideal: subviews.map { $0.dimensions(in: .unspecified) })
  }

  private func fit(_ width: CGFloat?, subviews: Subviews, cache: inout Cache) -> Fit {
    if cache.width == width, let fit = cache.fit { return fit }
    let fit = measure(width ?? .infinity, subviews: subviews, ideal: cache.ideal)
    cache.width = width
    cache.fit = fit
    return fit
  }

  private func measure(_ available: CGFloat, subviews: Subviews, ideal: [ViewDimensions]) -> Fit {
    let full = ideal[0]
    let suffixIndex = hasHours ? 2 : 1
    if ideal.indices.contains(suffixIndex) {
      let suffix = ideal[suffixIndex]
      if full.width + Self.suffixGap + suffix.width <= available {
        return Fit(index: 0, width: full.width, digits: full, suffix: suffix)
      }
    }

    // Drop the suffix before shrinking. Drop minutes only below the full form's minimum width.
    let index = hasHours && available < full.width * Self.minimumScale ? 1 : 0
    let chosen = ideal[index]
    let target = min(available, chosen.width)
    let proposal = ProposedViewSize(width: target, height: nil)
    let digits = target < chosen.width ? subviews[index].dimensions(in: proposal) : chosen
    return Fit(index: index, width: target, digits: digits)
  }

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) -> CGSize {
    fit(proposal.width, subviews: subviews, cache: &cache).size
  }

  func explicitAlignment(
    of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
    subviews: Subviews, cache: inout Cache
  ) -> CGFloat? {
    guard guide == .firstTextBaseline else { return nil }
    return fit(proposal.width, subviews: subviews, cache: &cache).baseline
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) {
    let fit = fit(proposal.width, subviews: subviews, cache: &cache)
    let baseline = bounds.minY + fit.baseline
    for (index, view) in subviews.enumerated() {
      if index == fit.index {
        view.place(
          at: CGPoint(x: bounds.minX, y: baseline - fit.digits[.firstTextBaseline]),
          anchor: .topLeading, proposal: ProposedViewSize(width: fit.width, height: nil))
      } else if let suffix = fit.suffix, index == subviews.count - 1 {
        view.place(
          at: CGPoint(
            x: bounds.minX + fit.digits.width + Self.suffixGap,
            y: baseline - suffix[.firstTextBaseline]),
          anchor: .topLeading, proposal: .unspecified)
      } else {
        view.place(
          at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .topLeading, proposal: .zero)
      }
    }
  }
}
