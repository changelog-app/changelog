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
    let label: String
    var value: Value?
    let speech: String
  }

  let content: CareWidgetContent
  let now: Date
  var clockFormat: Date.FormatStyle = .dateTime.hour().minute()
  @Environment(\.dynamicTypeSize) private var typeSize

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
      ?? Row(glyph: .feed, label: "Not logged", speech: "No feed logged")
    if running == nil, feed != nil, let estimate = content.snapshot?.nextFeedAround {
      return [
        history,
        Row(
          glyph: .estimate, label: "Est. feed", value: clock(estimate),
          speech: "Estimated feed at \(estimate.formatted(clockFormat))"),
      ]
    }
    return [history, status("No estimate")]
  }

  var accessibilitySummary: String {
    ([Self.title] + rows.map(\.speech)).joined(separator: ". ") + "."
  }

  var body: some View {
    GeometryReader { proxy in
      let midpoint = proxy.size.width / 2
      ViewThatFits(in: .horizontal) {
        preferredRows(midpoint: midpoint, typeSize: typeSize)
        rowStack(midpoint: midpoint, label: 13, digits: 15, suffix: 12)
        rowStack(midpoint: midpoint, label: 12, digits: 12, suffix: 10)
      }
      .frame(
        maxWidth: .infinity, maxHeight: .infinity,
        alignment: rows.count == 1 ? .center : .leading)
    }
    .foregroundStyle(.primary)
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    .carePrivacy(.accessoryRectangular)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
  }

  func preferredRows(midpoint: CGFloat, typeSize: DynamicTypeSize) -> some View {
    let largeText = typeSize >= .xLarge
    let digits: CGFloat = hasLongDuration ? 15 : (largeText ? 16 : 18)
    return rowStack(midpoint: midpoint, label: largeText ? 14 : 13, digits: digits, suffix: 12)
  }

  private var hasLongDuration: Bool {
    rows.contains { row in
      guard case .duration(let hero, _) = row.value, let hour = hero.firstIndex(of: "h")
      else { return false }
      return hero[..<hour].count > 1
    }
  }

  private func history(running: Date?, feed: Date?) -> Row? {
    if let running {
      return Row(
        glyph: .running, label: "Feeding",
        value: .duration(DayLineWindow.hero(since: running, now: now, running: true), suffix: nil),
        speech: "Feed in progress, \(MinuteText.spokenElapsed(running, now: now))")
    }
    guard let feed else { return nil }
    if feed > now {
      return Row(
        glyph: .feed, label: "Last feed", value: clock(feed),
        speech: "Last feed at \(feed.formatted(clockFormat))")
    }
    let hero = DayLineWindow.hero(since: feed, now: now, running: false)
    let value: Value = hero == "just now" ? .words(hero) : .duration(hero, suffix: "ago")
    return Row(
      glyph: .feed, label: "Last feed", value: value,
      speech: "Last feed \(MinuteText.spoken(feed, now: now))")
  }

  private func status(_ text: String) -> Row {
    Row(glyph: .estimate, label: text, speech: text)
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

  private func rowStack(
    midpoint: CGFloat, label: CGFloat, digits: CGFloat, suffix: CGFloat
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: 0) {
          HStack(spacing: 5) {
            glyph(row.glyph).frame(width: 16, height: 16)
            word(
              row.label, size: row.value == nil ? digits : label,
              weight: row.value == nil ? .bold : .semibold)
          }
          .frame(width: row.value == nil ? nil : midpoint, alignment: .leading)
          if let value = row.value {
            valueView(value, digits: digits, suffix: suffix)
          }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: .infinity)
      }
    }
  }

  @ViewBuilder private func glyph(_ kind: Glyph) -> some View {
    switch kind {
    case .feed:
      CareGlyph(name: "glyph-nurse", size: 14)
    case .running:
      Circle().fill(.primary).overlay {
        CareGlyph(name: "glyph-nurse", size: 9).blendMode(.destinationOut)
      }
      .compositingGroup()
      .frame(width: 15, height: 15)
    case .estimate:
      Circle()
        .strokeBorder(style: StrokeStyle(lineWidth: 1.33, dash: [2.27, 1.73]))
        .foregroundStyle(.secondary)
        .frame(width: 13, height: 13)
    }
  }

  @ViewBuilder private func valueView(
    _ value: Value, digits: CGFloat, suffix: CGFloat
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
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
        word(text, size: suffix, weight: .bold)
      }
    }
    .monospacedDigit()
  }

  private func word(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
    Text(text)
      .font(.system(size: size, weight: weight, design: .rounded))
      .lineLimit(1)
      .fixedSize()
      // XCUITest also exposes leaf text under ignored children (#509).
      .accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}
