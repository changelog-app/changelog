import Core
import SwiftUI
import WidgetKit

struct CareAccessoryFace: View {
  enum Kind {
    case feed, diaper

    var title: String { self == .feed ? "Last feed" : "Last diaper" }
    var glyph: String { self == .feed ? "glyph-nurse" : "glyph-diaper" }
  }

  @ScaledMetric(relativeTo: .title3) private var heroScale = 1.0
  let kind: Kind
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily

  private var running: Date? { kind == .feed ? content.snapshot?.runningFeedStart : nil }
  private var date: Date? {
    kind == .feed ? (running ?? content.snapshot?.lastFeedStart) : content.snapshot?.lastDiaper
  }

  var accessibilitySummary: String {
    let summary: String
    if let running {
      summary = "Feed in progress, \(MinuteText.spokenElapsed(running, now: now))."
    } else {
      let age = date.map { MinuteText.spokenAge($0, now: now) } ?? status
      summary = "\(kind.title), \(age)."
    }
    return content.practice ? "Practice. \(summary)" : summary
  }

  private var status: String { content.unavailable ? "Unavailable" : "Not logged" }

  var body: some View {
    Group {
      if family == .accessoryInline {
        Label(inlineText, image: "\(kind.glyph)-lock")
      } else {
        ZStack {
          AccessoryWidgetBackground()
          ViewThatFits {
            stack(showGlyph: true, showCaption: true)
            stack(showGlyph: content.practice == false, showCaption: content.practice)
            stack(showGlyph: false, showCaption: content.practice)
          }
          .padding(4)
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

  private func stack(showGlyph: Bool, showCaption: Bool) -> some View {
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
      if let date, running != nil || now.timeIntervalSince(date) >= 60 {
        let value = DayLineWindow.hero(since: date, now: now, running: running != nil)
        CareAccessoryHero(value: value)
      } else {
        Text(date.map { MinuteText.ago($0, now: now) } ?? status)
          .font(.system(.caption2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.65)
      }
      if showCaption, let caption {
        Text(caption)
          .font(.system(size: 9.5 * heroScale, weight: .semibold, design: .rounded))
          .foregroundStyle(.secondary)
      }
    }
  }
}

struct CareAccessoryHero: View {
  @ScaledMetric(relativeTo: .title3) private var scale = 1.0
  let value: String

  var body: some View {
    let size = (value.contains("h") ? 17.0 : 19.0) * scale
    HStack(alignment: .firstTextBaseline, spacing: size * 0.14) {
      ForEach(value.split(separator: " "), id: \.self) { part in
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(part.dropLast()).font(.system(size: size, weight: .bold, design: .rounded))
          Text(part.suffix(1)).font(.system(size: size * 0.5, weight: .bold, design: .rounded))
        }
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.65)
  }
}
