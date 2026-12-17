import Core
import SwiftUI

struct EstimateBox: View {
  let estimate: NextFeedEstimate
  let intervalMinutes: Int
  let openSettings: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    switch estimate {
    case .off:
      Button(action: openSettings) {
        card(
          Text("Next feed estimate is off"),
          detail: Text("Turn it on in Settings.")
        )
        .frame(minHeight: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens Settings")
      .accessibilityIdentifier("nextFeedEstimate")
    case .noFeed:
      card(Text("Next feed estimate: after the first feed"))
        .accessibilityIdentifier("nextFeedEstimate")
    case .running:
      EmptyView()
    case .around(let date):
      let time = Text(date.formatted(date: .omitted, time: .shortened)).bold()
      card(Text("Next feed estimate: around \(time)"), detail: intervalFootnote)
        .accessibilityIdentifier("nextFeedEstimate")
    }
  }

  private var intervalFootnote: Text {
    let hours = intervalMinutes / 60
    let minutes = intervalMinutes % 60
    if hours == 0 { return Text("Every \(minutes) min, from your setting") }
    if minutes == 0 { return Text("Every \(hours) h, from your setting") }
    return Text("Every \(hours) h \(minutes) min, from your setting")
  }

  private func card(_ title: Text, detail: Text? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Pebble.Spacing.estimateIconGap) {
      Image(systemName: "clock")
        .font(Pebble.TypeStyle.estimate)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        title.font(Pebble.TypeStyle.estimate)
        if let detail {
          detail
            .font(Pebble.TypeStyle.estimateFootnote)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.estimatePaddingHorizontal)
    .padding(.vertical, Pebble.Spacing.estimatePaddingVertical)
    .overlay {
      RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox)
        .strokeBorder(
          palette.estimateOutline(for: contrast),
          style: StrokeStyle(
            lineWidth: Pebble.Size.estimateStroke, dash: Pebble.Size.estimateDash)
        )
    }
    .accessibilityElement(children: .combine)
  }
}
