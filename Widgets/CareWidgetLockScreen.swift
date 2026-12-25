import Core
import SwiftUI

struct CareWidgetLockScreen: View {
  let content: CareWidgetContent
  let now: Date
  let width: CGFloat

  private static let defaultSize = 19.0
  @ScaledMetric(relativeTo: .title3) private var heroSize = defaultSize
  @ScaledMetric(relativeTo: .caption) private var statusSize = 12.0
  /// 16 pt glyph, 3 pt gap.
  private static let glyphSlot = 19.0, trailing = 3.0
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
          heads.frame(minHeight: 22)
        }
      }
    }
    .fontDesign(.rounded)
    .monospacedDigit()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(speech)
  }

  private var heads: some View {
    CareTimesRow {
      head(feed, active: running != nil) {
        feedGlyph
      }
    } diaper: {
      head(diaper, active: false) {
        CareGlyph(name: "glyph-diaper", size: 16)
      }
    }
  }

  private func head(_ date: Date?, active: Bool, @ViewBuilder glyph: () -> some View) -> some View {
    // A real Lock Screen gives this face about 147 pt. Use the largest size that fits. Under ten hours, larger text
    // shrinks as far as default text does before it loses the minutes.
    let short = date.map { now.timeIntervalSince($0) < 10 * 3_600 } ?? false
    let smallest = (short ? Self.defaultSize : heroSize) * CareTimeFit.smaller
    return CareTimeValue(
      date: date, now: now, active: active,
      sizes: Array(stride(from: heroSize, through: smallest, by: -0.5)),
      room: width / 2 - Self.glyphSlot - Self.trailing,
      statusFont: .system(size: statusSize, weight: .bold, design: .rounded)
    )
    .frame(minHeight: 16)
    .padding(.leading, Self.glyphSlot)
    .overlay(alignment: .leading) {
      glyph().frame(width: 16).accessibilityHidden(true)
    }
    .padding(.trailing, Self.trailing)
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

  private func elapsed(_ date: Date?, active: Bool = false) -> String {
    guard let date else { return "not logged" }
    if date > now { return date.formatted(.dateTime.hour().minute()) }
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes == 0 && !active { return "just now" }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [
      hours > 0 ? duration(hours, unit: .hours) : nil,
      hours == 0 || remainder > 0 ? duration(remainder, unit: .minutes) : nil,
    ]
    let duration = parts.compactMap { $0 }.joined(separator: " ")
    return active ? duration : "\(duration) ago"
  }

  private func duration(_ count: Int, unit: UnitDuration) -> String {
    Measurement(value: Double(count), unit: unit).formatted(
      .measurement(width: .wide, usage: .asProvided))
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
        "Last feed, \(elapsed(feed))"
      } else {
        "Feed in progress, \(elapsed(running, active: true))"
      }
    let times = "\(feedSpeech). Last diaper, \(elapsed(diaper))."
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
