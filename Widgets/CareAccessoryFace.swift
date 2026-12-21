import Core
import SwiftUI
import WidgetKit

struct CareAccessoryFace: View {
  enum Kind {
    case feed, diaper

    var title: String { self == .feed ? "Last feed" : "Last diaper" }
    var glyph: String { self == .feed ? "glyph-nurse" : "glyph-diaper" }
  }

  let kind: Kind
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily

  private var running: Date? { kind == .feed ? content.snapshot?.runningFeedStart : nil }
  private var date: Date? {
    kind == .feed ? (running ?? content.snapshot?.lastFeedStart) : content.snapshot?.lastDiaper
  }

  var heroValue: String? {
    guard let date, running != nil || now.timeIntervalSince(date) >= 60 else { return nil }
    return DayLineWindow.hero(since: date, now: now, running: running != nil)
  }

  var heroBaseSize: CGFloat { heroValue?.contains("h") == true ? 17 : 19 }

  var accessibilitySummary: String {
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
          Image("\(kind.glyph)-lock").visualOnly()
        }
      } else {
        ZStack {
          AccessoryWidgetBackground()
          ViewThatFits {
            circularContent()
            circularContent(showGlyph: !content.practice, showCaption: content.practice)
            circularContent(showGlyph: false, showCaption: content.practice)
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
    let text: String
    if let running {
      text = "\(MinuteText.elapsed(running, now: now)) feed"
    } else {
      text = date.map { MinuteText.ago($0, now: now) } ?? status
    }
    return content.practice ? "Practice · \(text)" : text
  }

  private var caption: String? {
    if content.practice { return "Practice" }
    if running != nil { return "feed" }
    if let date, now.timeIntervalSince(date) >= 60 { return "ago" }
    return nil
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

struct CareAccessoryCaption: View {
  @ScaledMetric(relativeTo: .title3) private var size = 9.5
  let text: String
  var maximumSize: CGFloat = .infinity

  var body: some View {
    Text(text)
      .font(.system(size: min(size, maximumSize), weight: .semibold, design: .rounded))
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
  func visualOnly() -> some View {
    accessibilityRepresentation { EmptyView() }
      .accessibilityHidden(true)
  }
}
