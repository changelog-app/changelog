import ActivityKit
import SwiftUI
import WidgetKit

extension FeedTimerKind {
  fileprivate var label: LocalizedStringKey { self == .nursing ? "Feeding" : "Pumping" }
  fileprivate var glyph: String { self == .nursing ? "glyph-nurse" : "glyph-pump" }
}

private struct KindGlyph: View {
  let kind: FeedTimerKind

  var body: some View {
    Image(kind.glyph, bundle: CareGlyph.assetBundle)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .widgetLayoutMark(.obstacle)
      .foregroundStyle(PebblePalette.dark.chipGlyph)
      .accessibilityLabel(Text(kind.label))
      .privacySensitive()
  }
}

struct ElapsedTimer: View {
  let state: FeedTimerAttributes.ContentState

  var text: Text {
    let start = Date(timeIntervalSince1970: Double(state.startedAtMs) / 1_000)
    let end = state.endedAtMs.map { max(start, Date(timeIntervalSince1970: Double($0) / 1_000)) }
    return Text(
      timerInterval: start...max(start, end ?? .distantFuture), pauseTime: end, countsDown: false)
  }

  var body: some View {
    text
      .monospacedDigit()
      .lineLimit(1)
      .accessibilityLabel("Elapsed time")
      .accessibilityValue(text)
      .privacySensitive()
  }
}

struct FeedTimerIslandFace: View {
  enum Region { case expanded, leading, trailing, minimal }

  let kind: FeedTimerKind?
  let elapsed: ElapsedTimer
  let region: Region

  var body: some View {
    switch region {
    case .expanded:
      VStack(alignment: .leading, spacing: 2) {
        if let kind {
          Text(kind.label).font(.headline)
        }
        elapsed.font(.title2.bold()).foregroundStyle(PebblePalette.dark.timer)
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("feedTimerExpanded")
      .privacySensitive()
    case .leading:
      if let kind { KindGlyph(kind: kind) }
    case .trailing:
      compactTimer.frame(maxWidth: 58)
    case .minimal:
      if let kind {
        KindGlyph(kind: kind).accessibilityValue(elapsed.text)
      } else {
        compactTimer
      }
    }
  }

  private var compactTimer: some View {
    ViewThatFits {
      elapsed.font(.caption2)
      elapsed.font(.caption2).minimumScaleFactor(0.65).dynamicTypeSize(...DynamicTypeSize.large)
    }
  }
}

struct FeedTimerCard: View {
  @Environment(\.colorScheme) private var colorScheme
  let kind: FeedTimerKind?
  let elapsed: ElapsedTimer
  private var palette: PebblePalette { colorScheme == .dark ? .dark : .light }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let kind {
        Text(kind.label).font(.headline).foregroundStyle(palette.textPrimary)
      }
      elapsed.font(.title.bold()).foregroundStyle(palette.timer)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("feedTimerLockScreen")
    .privacySensitive()
    .activityBackgroundTint(palette.surfaceRaised)
  }
}
