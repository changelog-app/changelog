import Core
import SwiftUI
import WidgetKit

struct NextFeedAccessoryFace: View {
  static let title = "Next feed estimate"
  static let galleryDescription =
    "See the next feed estimate and how long ago the last feed started."

  enum Value: Equatable {
    case duration(String, suffix: String?)
    case clock(String, period: String?)
    case words(String)
  }

  enum Glyph: Equatable { case feed, running, estimate }

  struct Row: Equatable {
    let glyph: Glyph
    let value: Value
    let speech: String
  }

  let content: CareWidgetContent
  let now: Date
  var clockFormat: Date.FormatStyle = .dateTime.hour().minute()
  var previewInk: Color?
  // Tag ink by part for raster bounds tests without changing layout.
  var marksTextParts = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.legibilityWeight) private var legibilityWeight
  @Environment(\.widgetRenderingMode) private var renderingMode

  private final class AssetBundle {}

  var rows: [Row] {
    if content.unavailable { return [status("Unavailable")] }
    let running = content.snapshot?.runningFeedStart
    let feed = content.snapshot?.lastFeedStart
    if content.practice {
      return history(running: running, feed: feed).map { [$0, status(content.modeLabel)] }
        ?? [status(content.modeLabel)]
    }
    let history =
      history(running: running, feed: feed)
      ?? Row(glyph: .feed, value: .words("Not logged"), speech: "No feed logged")
    if running == nil, feed != nil, let estimate = content.snapshot?.nextFeedAround {
      let passed = EstimateStage.hasPassed(estimate, now: now)
      return [
        history,
        Row(
          glyph: .estimate, value: passed ? .words("around now") : clock(estimate),
          speech: passed
            ? "Estimated feed around now"
            : "Estimated feed at \(estimate.formatted(clockFormat))"),
      ]
    }
    return [history, status("No estimate")]
  }

  var accessibilitySummary: String {
    ([Self.title] + rows.map(\.speech)).joined(separator: ". ") + "."
  }

  var body: some View {
    ViewThatFits {
      if typeSize >= .xxLarge {
        rowStack(digits: 24, suffix: 15)
      }
      if typeSize >= .xxLarge {
        rowStack(digits: 23, suffix: 14)
      }
      if typeSize >= .xLarge {
        rowStack(digits: 22, suffix: 14)
      }
      rowStack(digits: 21, suffix: 13)
      rowStack(digits: 20, suffix: 12)
      rowStack(digits: 19, suffix: 12)
      rowStack(digits: 18, suffix: 11)
      rowStack(digits: 17, suffix: 10)
      rowStack(digits: 17, suffix: 9, compact: true)
    }
    .frame(
      minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .leading
    )
    .foregroundStyle(previewInk ?? .primary)
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    .carePrivacy(.accessoryRectangular)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
  }

  private func history(running: Date?, feed: Date?) -> Row? {
    if let running {
      return Row(
        glyph: .running,
        value: .duration(DayLineWindow.hero(since: running, now: now, running: true), suffix: nil),
        speech: "Feed in progress, \(MinuteText.spokenElapsed(running, now: now))")
    }
    guard let feed else { return nil }
    if feed > now {
      return Row(
        glyph: .feed, value: clock(feed),
        speech: "Last feed at \(feed.formatted(clockFormat))")
    }
    let hero = DayLineWindow.hero(since: feed, now: now, running: false)
    let value: Value = hero == "just now" ? .words(hero) : .duration(hero, suffix: "ago")
    return Row(
      glyph: .feed, value: value,
      speech: "Last feed \(MinuteText.spoken(feed, now: now))")
  }

  private func status(_ text: String) -> Row {
    Row(glyph: .estimate, value: .words(text), speech: text)
  }

  private func clock(_ date: Date) -> Value {
    let formatted = date.formatted(clockFormat.attributed)
    var time = ""
    var period = ""
    for run in formatted.runs {
      let part = String(formatted[run.range].characters)
      if run.dateField == .amPM {
        period += part
      } else {
        time += part
      }
    }
    return .clock(
      time.trimmingCharacters(in: .whitespaces), period: period.isEmpty ? nil : period)
  }

  private func rowStack(digits: CGFloat, suffix: CGFloat, compact: Bool = false) -> some View {
    // `ViewThatFits` picks by the height the digits need. Rows then spread to the approved 32 pt where there is room.
    let height = max(20, (digits * 1.08).rounded())
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: 8) {
          glyph(row.glyph).frame(width: 20, height: 20)
            .accessibilityHidden(true)
          valueView(row.value, digits: digits, suffix: suffix, compact: compact)
            .fontWidth(compact ? .compressed : nil)
        }
        .fixedSize()
        .frame(minHeight: height, idealHeight: height, maxHeight: 32)
      }
    }
  }

  @ViewBuilder private func glyph(_ kind: Glyph) -> some View {
    switch kind {
    case .feed:
      feedGlyph(size: 20)
    case .running:
      Circle().fill(previewInk ?? .primary).overlay {
        feedGlyph(size: 12).blendMode(.destinationOut)
      }
      .compositingGroup()
      .frame(width: 20, height: 20)
    case .estimate:
      Circle()
        .strokeBorder(style: StrokeStyle(lineWidth: 1.67, dash: [2.83, 2.17]))
        .foregroundStyle(previewInk ?? .primary)
        .frame(width: 16, height: 16)
    }
  }

  private func feedGlyph(size: CGFloat) -> some View {
    Image(decorative: "glyph-nurse", bundle: Bundle(for: AssetBundle.self))
      .renderingMode(.template).resizable()
      .widgetAccentedRenderingMode(renderingMode == .accented ? .accentedDesaturated : nil)
      .scaledToFit().frame(width: size, height: size)
  }

  @ViewBuilder private func valueView(
    _ value: Value, digits: CGFloat, suffix: CGFloat, compact: Bool
  ) -> some View {
    let design: Font.Design = compact ? .default : .rounded
    HStack(alignment: .firstTextBaseline, spacing: compact ? 1.5 : 5) {
      switch value {
      case .duration(let hero, let tail):
        HStack(alignment: .firstTextBaseline, spacing: compact ? 1 : digits * 0.13) {
          ForEach(Array(hero.split(separator: " ").enumerated()), id: \.offset) { index, part in
            HStack(alignment: .firstTextBaseline, spacing: 1) {
              word(
                String(part.dropLast()), size: digits, weight: .bold, design: design,
                part: index * 2 + 1)
              word(
                String(part.suffix(1)), size: max(Pebble.Widget.smallestText, digits / 2),
                weight: .bold, design: design,
                part: index * 2 + 2)
            }
          }
        }
        if let tail {
          word(
            tail, size: suffix, weight: .semibold, design: design,
            part: hero.contains(" ") ? 5 : 3)
        }
      case .clock(let time, let period):
        word(time, size: digits, weight: .bold, design: design)
        if let period { word(period, size: suffix, weight: .semibold, design: design, part: 2) }
      case .words(let text):
        word(text, size: suffix + 3, weight: .bold, design: design)
          // Rounded lowercase j draws left of its layout bounds.
          .padding(.leading, text == "just now" ? 2 : 0)
      }
    }
    .monospacedDigit()
  }

  private func word(
    _ text: String, size: CGFloat, weight: Font.Weight, design: Font.Design, part: Int = 1
  ) -> some View {
    let effectiveWeight: Font.Weight =
      legibilityWeight == .bold ? (weight == .bold ? .heavy : .bold) : weight
    let ink =
      marksTextParts
      ? Color(
        .sRGB, red: Double(part & 1), green: Double((part >> 1) & 1),
        blue: Double((part >> 2) & 1))
      : (weight == .bold ? previewInk ?? .primary : previewInk?.opacity(0.78) ?? .secondary)
    return Text(text)
      .font(.system(size: size, weight: effectiveWeight, design: design))
      .foregroundStyle(ink)
      .lineLimit(1)
      .fixedSize()
      // XCUITest also exposes leaf text under ignored children (#509).
      .accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}
