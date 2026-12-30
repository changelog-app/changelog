import Core
import SwiftUI

struct CareWidgetLockScreen: View {
  let content: CareWidgetContent
  let now: Date
  let width: CGFloat

  @ScaledMetric(relativeTo: .title3) private var heroSize = 19.0
  @ScaledMetric(relativeTo: .caption) private var statusSize = 12.0
  private let slot = CareTimesSlot(.accessoryRectangular)
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.locale) private var locale
  @Environment(\.legibilityWeight) private var legibilityWeight

  private var running: Date? { content.snapshot?.runningFeedStart }
  private var feed: Date? { running ?? content.snapshot?.lastFeedStart }
  private var diaper: Date? { content.snapshot?.lastDiaper }
  private var estimate: EstimateMarker? {
    content.practice ? nil : content.snapshot?.estimateMarker(now: now)
  }
  private var marks: [WidgetSnapshot.Mark] {
    content.practice ? [] : content.snapshot?.visibleMarks(now: now) ?? []
  }

  var body: some View {
    Group {
      if content.isDemoSession {
        Text(content.modeLabel).font(.caption.weight(.bold))
          .widgetLayoutMark(.text, "mode")
      } else if content.unavailable {
        VStack(alignment: .leading, spacing: 4) {
          if content.practice {
            Text("Practice").font(.caption2).widgetLayoutMark(.text, "mode")
          }
          Text("Unavailable").font(.caption.weight(.bold))
            .widgetLayoutMark(.text, "unavailable")
        }
      } else {
        // A status on two lines needs the height, so the day line goes down to its smallest.
        VStack(spacing: wraps ? 0 : 2) {
          dayLine.frame(maxHeight: wraps ? 22 : nil)
          Spacer(minLength: 0).layoutPriority(wraps ? -1 : 0)
          heads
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
    // A status on two lines: centre both halves on the glyphs, as Small does.
    CareTimesRow(
      slot: slot, alignment: wraps ? .center : .firstTextBaseline, minHeight: 22
    ) { half in
      if half == .feed { feedGlyph } else { CareGlyph(name: "glyph-diaper", size: 16) }
    } value: { half in
      half == .feed ? value(feed, active: running != nil) : value(diaper, active: false)
    }
  }

  private var wraps: Bool {
    isWrapped(feed, active: running != nil) || isWrapped(diaper, active: false)
  }

  private func isWrapped(_ date: Date?, active: Bool) -> Bool {
    let bold = legibilityWeight == .bold
    guard let date else {
      return CareTimeFit.wraps("Not logged", room: slot.room(width), boldText: bold)
    }
    return !active && date <= now && now.timeIntervalSince(date) < 60
      && CareTimeFit.wraps("just now", room: slot.room(width) - 2, boldText: bold)
  }

  private func value(_ date: Date?, active: Bool) -> CareTimeValue {
    CareTimeValue(
      date: date, now: now, active: active,
      sizes: CareTimeFit.sizes(
        .accessoryRectangular, scaled: heroSize,
        keepsMinutes: CareTimeFit.keepsMinutes(date, now: now)),
      room: slot.room(width),
      statusFont: .system(size: statusSize, weight: .bold, design: .rounded)
    )
  }

  private var dayLine: some View {
    HStack(spacing: 6) {
      if content.practice {
        Text("Practice").font(.caption2.weight(.semibold))
          .widgetLayoutMark(.text, "mode")
          .lineLimit(1)
          .fixedSize()
          .padding(.horizontal, 6).padding(.vertical, 1)
          .widgetLayoutMark(.container)
          .background { Capsule().fill(.primary).opacity(0.16) }
      }
      CareLockDayLine(
        now: now, marks: marks, running: content.practice ? nil : running,
        estimate: estimate,
        axisOnly: content.practice, ticks: dynamicTypeSize < .xLarge
      )
      .widgetLayoutMark(.region, "day line")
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
    if date > now { return date.formatted(.dateTime.locale(locale).hour().minute()) }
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

  /// The ring has no words, so the estimate is spoken once it follows now.
  private var aroundNow: String { estimate == .now ? " " + CareDayLine.aroundNowSpeech : "" }

  var speech: String {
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
      return prefix + times + aroundNow
    }
    let lanes = DayLineWindow.lanes(marks)
    let past = DayLineWindow(now: now).start...now
    let feeds = lanes.feeds.count + (running.map(past.contains) == true ? 1 : 0)
    let counts = "\(quantity(feeds, "feed")) and \(quantity(lanes.diapers.count, "diaper"))"
    return "\(times) Last 12 hours: \(counts).\(aroundNow)"
  }
}
