import Core
import SwiftUI
import WidgetKit

struct CareAccessoryFace: View {
  enum Kind {
    case feed, diaper, estimate

    var title: String {
      switch self {
      case .feed: "Last feed"
      case .diaper: "Last diaper"
      case .estimate: "Next feed estimate"
      }
    }

    var glyph: String { self == .diaper ? "glyph-diaper" : "glyph-nurse" }
  }

  let kind: Kind
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily

  private var running: Date? {
    guard kind != .diaper, kind != .estimate || !content.practice else { return nil }
    return content.snapshot?.runningFeedStart
  }

  private var date: Date? {
    switch kind {
    case .feed: running ?? content.snapshot?.lastFeedStart
    case .diaper: content.snapshot?.lastDiaper
    case .estimate: running
    }
  }

  private var showsEstimateFace: Bool { kind == .estimate && running == nil }

  var estimate: Date? {
    guard showsEstimateFace, !content.practice else { return nil }
    return content.snapshot?.nextFeedAround
  }

  var heroValue: String? {
    guard let date, running != nil || now.timeIntervalSince(date) >= 60 else { return nil }
    return DayLineWindow.hero(since: date, now: now, running: running != nil)
  }

  var heroBaseSize: CGFloat { heroValue?.contains("h") == true ? 17 : 19 }

  var accessibilitySummary: String {
    if showsEstimateFace {
      if let estimate {
        return "Next feed estimate: around \(estimate.formatted(.dateTime.hour().minute()))."
      }
      if content.unavailable { return "\(kind.title), Unavailable." }
      if content.practice { return "Practice." }
      return "No next feed estimate."
    }
    let summary: String
    if let running {
      summary = "Feed in progress, \(MinuteText.spokenElapsed(running, now: now))."
    } else {
      let age = date.map { MinuteText.spoken($0, now: now) } ?? status
      summary = "\(kind.title), \(age)."
    }
    return content.practice ? "Practice. \(summary)" : summary
  }

  private var status: String { content.unavailable ? "Unavailable" : "Not logged" }

  var body: some View {
    ZStack {
      if family == .accessoryInline {
        // XCUITest still lists leaves under the root's ignored children; hide each leaf (#509).
        Label {
          Text(inlineText).visualOnly()
        } icon: {
          Image(showsEstimateFace ? "glyph-estimate" : "\(kind.glyph)-lock").visualOnly()
        }
      } else {
        ZStack {
          AccessoryWidgetBackground()
          if showsEstimateFace {
            estimateCircle
          } else {
            ViewThatFits {
              circularContent()
              circularContent(showGlyph: !content.practice, showCaption: content.practice)
              circularContent(showGlyph: false, showCaption: content.practice)
            }
          }
        }
      }
    }
    .foregroundStyle(.primary)
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    .carePrivacy(family)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
  }

  private var inlineText: String {
    if showsEstimateFace {
      if let estimate { return "around \(estimate.formatted(.dateTime.hour().minute()))" }
      return content.practice || content.unavailable ? estimateStatus : "no estimate"
    }
    let text: String
    if let running {
      text = "\(MinuteText.elapsed(running, now: now)) feed"
    } else {
      text = date.map { MinuteText.ago($0, now: now) } ?? status
    }
    return content.practice ? "Practice · \(text)" : text
  }

  private var estimateStatus: String {
    if content.unavailable { return "Unavailable" }
    return content.practice ? "Practice" : "No estimate"
  }

  private var estimateCircle: some View {
    ZStack {
      Circle()
        .strokeBorder(style: StrokeStyle(lineWidth: 1.6, dash: [3.4, 2.6]))
        .foregroundStyle(.secondary)
        .opacity(estimate == nil && !content.practice && !content.unavailable ? 0.5 : 1)
        .padding(3)
      if let estimate {
        let clock = estimate.formatted(.dateTime.hour().minute().attributed)
        let period = clock.runs.first(where: { $0.dateField == .amPM }).map {
          String(clock[$0.range].characters)
        }
        let time = clock.runs.filter { $0.dateField != .amPM }.map {
          String(clock[$0.range].characters)
        }.joined().trimmingCharacters(in: .whitespaces)
        ViewThatFits {
          VStack(spacing: 0) {
            CareAccessoryCaption(text: "around")
            EstimateClock(time: time)
            if let period { CareAccessoryCaption(text: period) }
          }
          VStack(spacing: 0) {
            EstimateClock(time: time)
            if let period { CareAccessoryCaption(text: period) }
          }
        }
        .padding(6)
      } else {
        Text(estimateStatus)
          .font(.system(.caption2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.65)
          .padding(8)
          .visualOnly()
      }
    }
    .accessibilityHidden(true)
  }

  private var caption: String? {
    if content.practice { return "Practice" }
    if running != nil { return "feed" }
    if let date, now.timeIntervalSince(date) >= 60 { return "ago" }
    return nil
  }

  private struct EstimateClock: View {
    @ScaledMetric(relativeTo: .title3) private var size = 19.0
    let time: String

    var body: some View {
      Text(time)
        .font(.system(size: size, weight: .bold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .visualOnly()
    }
  }

  func circularContent(
    showGlyph: Bool = true, showCaption: Bool = true
  ) -> some View {
    VStack(spacing: 0) {
      if showGlyph {
        Group {
          if running != nil {
            ZStack {
              Circle().fill(.primary)
              CareGlyph(name: kind.glyph, size: 22 * 0.6)
                .blendMode(.destinationOut)
            }
            .compositingGroup()
            .frame(width: 22, height: 22)
          } else {
            CareGlyph(name: kind.glyph, size: kind == .feed ? 19 : 21)
          }
        }
        .frame(height: 22)
      }
      if let value = heroValue {
        CareAccessoryHero(value: value, baseSize: heroBaseSize)
      } else {
        Text(date.map { MinuteText.ago($0, now: now) } ?? status)
          .font(.system(.caption2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.65)
          .visualOnly()
      }
      if showCaption, let caption {
        CareAccessoryCaption(text: caption)
      }
    }
    .padding(4)
    .accessibilityHidden(true)
  }
}

private struct CareAccessoryCaption: View {
  @ScaledMetric(relativeTo: .title3) private var size = 9.5
  let text: String

  var body: some View {
    Text(text)
      .font(.system(size: size, weight: .semibold, design: .rounded))
      .foregroundStyle(.secondary)
      .accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}

private struct CareAccessoryHero: View {
  @ScaledMetric(relativeTo: .title3) private var scale = 1.0
  let value: String
  let baseSize: CGFloat

  var body: some View {
    // Keep both digit groups at full width in the circular slot as Dynamic Type grows.
    let size = value.contains("h") ? min(baseSize * scale, baseSize) : baseSize * scale
    HStack(alignment: .firstTextBaseline, spacing: size * 0.14) {
      ForEach(value.split(separator: " "), id: \.self) { part in
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(part.dropLast()).font(.system(size: size, weight: .bold, design: .rounded))
            .visualOnly()
          Text(part.suffix(1)).font(.system(size: size * 0.5, weight: .bold, design: .rounded))
            .visualOnly()
        }
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.65)
    .accessibilityHidden(true)
  }
}

extension View {
  fileprivate func visualOnly() -> some View {
    accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}
