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
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.legibilityWeight) private var legibilityWeight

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
      return [
        history,
        Row(
          glyph: .estimate, value: clock(estimate),
          speech: "Estimated feed at \(estimate.formatted(clockFormat))"),
      ]
    }
    return [history, status("No estimate")]
  }

  var accessibilitySummary: String {
    ([Self.title] + rows.map(\.speech)).joined(separator: ". ") + "."
  }

  var body: some View {
    let large = typeSize >= .xLarge
    let largest = typeSize >= .xxLarge
    ViewThatFits(in: .horizontal) {
      rowStack(digits: largest ? 24 : (large ? 23 : 21), suffix: largest ? 15 : (large ? 14 : 13))
      rowStack(digits: 21, suffix: 13)
      rowStack(digits: 18, suffix: 12)
      rowStack(digits: 15, suffix: 10)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .foregroundStyle(.primary)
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

  private func rowStack(digits: CGFloat, suffix: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: 8) {
          glyph(row.glyph).frame(width: 20, height: 20)
            .accessibilityHidden(true)
          valueView(row.value, digits: digits, suffix: suffix)
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: .infinity)
      }
    }
  }

  @ViewBuilder private func glyph(_ kind: Glyph) -> some View {
    switch kind {
    case .feed:
      CareGlyph(name: "glyph-nurse", size: 20)
    case .running:
      Circle().fill(.primary).overlay {
        CareGlyph(name: "glyph-nurse", size: 12).blendMode(.destinationOut)
      }
      .compositingGroup()
      .frame(width: 20, height: 20)
    case .estimate:
      Circle()
        .strokeBorder(style: StrokeStyle(lineWidth: 1.67, dash: [2.83, 2.17]))
        .foregroundStyle(.secondary)
        .frame(width: 16, height: 16)
    }
  }

  @ViewBuilder private func valueView(
    _ value: Value, digits: CGFloat, suffix: CGFloat
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
      switch value {
      case .duration(let hero, let tail):
        HStack(alignment: .firstTextBaseline, spacing: digits * 0.13) {
          ForEach(hero.split(separator: " "), id: \.self) { part in
            HStack(alignment: .firstTextBaseline, spacing: 0) {
              word(String(part.dropLast()), size: digits, weight: .bold)
              word(String(part.suffix(1)), size: digits / 2, weight: .bold)
            }
          }
        }
        if let tail { word(tail, size: suffix, weight: .semibold).foregroundStyle(.secondary) }
      case .clock(let time, let period):
        word(time, size: digits, weight: .bold)
        if let period { word(period, size: suffix, weight: .semibold).foregroundStyle(.secondary) }
      case .words(let text):
        word(text, size: suffix + 3, weight: .bold)
          // Rounded lowercase j draws left of its layout bounds.
          .padding(.leading, text == "just now" ? 2 : 0)
      }
    }
    .monospacedDigit()
  }

  private func word(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
    let effectiveWeight: Font.Weight =
      legibilityWeight == .bold ? (weight == .bold ? .heavy : .bold) : weight
    return Text(text)
      .font(.system(size: size, weight: effectiveWeight, design: .rounded))
      .lineLimit(1)
      .fixedSize()
      // XCUITest also exposes leaf text under ignored children (#509).
      .accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}
