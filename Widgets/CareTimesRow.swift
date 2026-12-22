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
  private static let scales: [CGFloat] = [1, 0.94, 0.88, 0.82, 0.78]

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
    // ViewThatFits compares ideal widths. Give each size its own candidate.
    let candidates = forms.flatMap { value in Self.scales.map { duration(value, size * $0) } }
    return ViewThatFits(in: .horizontal) {
      if let suffix {
        Text("\(candidates[0]) \(suffix)")
      }
      ForEach(candidates.indices.dropLast(), id: \.self) { index in
        candidates[index]
      }
      candidates[candidates.count - 1].minimumScaleFactor(0.1)
    }
    .lineLimit(1)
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
