import Core
import SwiftUI

struct CareWidgetLockScreen: View {
  let content: CareWidgetContent
  let now: Date

  @ScaledMetric(relativeTo: .title3) private var heroSize = 19.0
  @ScaledMetric(relativeTo: .caption) private var statusSize = 12.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var running: Date? { content.snapshot?.runningFeedStart }
  private var feed: Date? { running ?? content.snapshot?.lastFeedStart }
  private var diaper: Date? { content.snapshot?.lastDiaper }
  private var marks: [WidgetSnapshot.Mark] {
    content.practice ? [] : content.snapshot?.visibleMarks(now: now) ?? []
  }

  var body: some View {
    Group {
      if content.isDemoSession {
        Text(content.modeLabel).font(.caption.weight(.bold))
      } else if content.unavailable {
        VStack(alignment: .leading, spacing: 4) {
          if content.practice { Text("Practice").font(.caption2) }
          Text("Unavailable").font(.caption.weight(.bold))
        }
      } else {
        VStack(spacing: 2) {
          dayLine
          Spacer(minLength: 0)
          ViewThatFits(in: .horizontal) {
            heads(glyphs: true)
            heads(glyphs: false)
          }
          .frame(minHeight: 22)
        }
      }
    }
    .fontDesign(.rounded)
    .monospacedDigit()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(speech)
  }

  private func heads(glyphs: Bool) -> some View {
    HStack(spacing: 0) {
      HStack(spacing: 5) {
        if glyphs { feedGlyph }
        hero(feed, active: running != nil)
      }
      .fixedSize(horizontal: glyphs, vertical: false)
      Spacer(minLength: 6)
      HStack(spacing: 5) {
        if glyphs { CareGlyph(name: "glyph-diaper", size: 16) }
        hero(diaper, active: false)
      }
      .fixedSize(horizontal: glyphs, vertical: false)
    }
  }

  private var dayLine: some View {
    HStack(spacing: 6) {
      if content.practice {
        Text("Practice").font(.caption2.weight(.semibold))
          .lineLimit(1)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background { Capsule().fill(.primary).opacity(0.16) }
      }
      CareLockDayLine(
        now: now, marks: marks, running: content.practice ? nil : running,
        estimate: content.practice ? nil : content.snapshot?.nextFeedAround,
        axisOnly: content.practice, ticks: dynamicTypeSize < .xLarge)
    }
  }

  @ViewBuilder private var feedGlyph: some View {
    if running != nil {
      Circle().fill(.primary).overlay {
        CareGlyph(name: "glyph-nurse", size: 9).blendMode(.destinationOut)
      }
      .compositingGroup()
      .frame(width: 15, height: 15)
    } else {
      CareGlyph(name: "glyph-nurse", size: 14)
    }
  }

  private func hero(_ date: Date?, active: Bool) -> some View {
    Group {
      if let date, date <= now {
        let value = DayLineWindow.hero(since: date, now: now, running: active)
        if value == "just now" {
          Text("just now").font(.system(size: statusSize, weight: .bold, design: .rounded))
        } else {
          HStack(alignment: .firstTextBaseline, spacing: heroSize * 0.13) {
            ForEach(value.split(separator: " "), id: \.self) { part in
              HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(String(part.dropLast()))
                  .font(.system(size: heroSize, weight: .bold, design: .rounded))
                Text(String(part.suffix(1)))
                  .font(.system(size: heroSize / 2, weight: .bold, design: .rounded))
              }
            }
          }
        }
      } else if let date {
        Text(date, format: .dateTime.hour().minute())
          .font(.system(size: statusSize, weight: .bold, design: .rounded))
      } else {
        Text("Not logged").font(.system(size: statusSize, weight: .bold, design: .rounded))
      }
    }
    .lineLimit(1).minimumScaleFactor(0.65)
  }

  private func elapsed(_ date: Date?, active: Bool = false) -> String {
    guard let date else { return "not logged" }
    if date > now { return date.formatted(.dateTime.hour().minute()) }
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes == 0 && !active { return "just now" }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [
      hours > 0 ? quantity(hours, "hour") : nil,
      hours == 0 || remainder > 0 ? quantity(remainder, "minute") : nil,
    ]
    let duration = parts.compactMap { $0 }.joined(separator: " ")
    return active ? duration : "\(duration) ago"
  }

  private func quantity(_ count: Int, _ unit: String) -> String {
    "\(count) \(unit)\(count == 1 ? "" : "s")"
  }

  private var speech: String {
    if content.isDemoSession { return content.modeLabel }
    let prefix = content.practice ? "Practice. " : ""
    if content.unavailable { return prefix + "Unavailable." }
    let feedSpeech =
      if running == nil {
        "Last feed \(elapsed(feed))"
      } else {
        "Feed in progress, \(elapsed(running, active: true))"
      }
    let times = "\(feedSpeech). Last diaper \(elapsed(diaper))."
    guard !content.practice, content.snapshot?.countsAreCurrent == true else {
      return prefix + times
    }
    let lanes = DayLineWindow.lanes(marks)
    let past = DayLineWindow(now: now).start...now
    let feeds = lanes.feeds.count + (running.map(past.contains) == true ? 1 : 0)
    let counts = "\(quantity(feeds, "feed")) and \(quantity(lanes.diapers.count, "diaper"))"
    return "\(times) Last 12 hours: \(counts)."
  }
}
