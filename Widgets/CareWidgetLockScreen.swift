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
      if content.unavailable {
        VStack(alignment: .leading, spacing: 4) {
          if content.practice { Text("Practice").font(.caption2) }
          Text("Unavailable").font(.caption.weight(.bold))
        }
      } else {
        VStack(spacing: 2) {
          heads.frame(minHeight: 22)
          Spacer(minLength: 0)
          dayLine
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
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      head(feed, active: running != nil) {
        feedGlyph
      }
      head(diaper, active: false) {
        CareGlyph(name: "glyph-diaper", size: 16)
      }
    }
  }

  private func head(_ date: Date?, active: Bool, @ViewBuilder glyph: () -> some View) -> some View {
    CareTimeValue(
      date: date, now: now, active: active, size: heroSize,
      statusFont: .system(size: statusSize, weight: .bold, design: .rounded)
    )
    .frame(minHeight: 16)
    .padding(.leading, 21)
    .overlay(alignment: .leading) {
      glyph().frame(width: 16).accessibilityHidden(true)
    }
    .careTimeHalf(clearance: 4)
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
    let prefix = content.practice ? "Practice. " : ""
    if content.unavailable { return prefix + "Unavailable." }
    let feedSpeech =
      if running == nil {
        "Last feed \(elapsed(feed))"
      } else {
        "Feed in progress, \(elapsed(running, active: true))"
      }
    let times = "\(feedSpeech). Last diaper \(elapsed(diaper))."
    guard !content.practice else { return prefix + times }
    let lanes = DayLineWindow.lanes(marks)
    let past = DayLineWindow(now: now).start...now
    let feeds = lanes.feeds.count + (running.map(past.contains) == true ? 1 : 0)
    let counts = "\(quantity(feeds, "feed")) and \(quantity(lanes.diapers.count, "diaper"))"
    return "\(times) Last 12 hours: \(counts)."
  }
}

extension View {
  func careTimeHalf(clearance: CGFloat) -> some View {
    padding(.trailing, clearance)
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }
}

struct CareTimeValue: View {
  let date: Date?
  let now: Date
  let active: Bool
  let size: CGFloat
  let statusFont: Font
  var suffix: Text?

  var body: some View {
    Group {
      if let date, date <= now {
        let value = DayLineWindow.hero(since: date, now: now, running: active)
        if value == "just now" {
          Text("just now").font(statusFont)
        } else {
          duration(value)
        }
      } else if let date {
        Text(date, format: .dateTime.hour().minute()).font(statusFont)
      } else {
        Text("Not logged").font(statusFont)
      }
    }
    .minimumScaleFactor(0.78)
  }

  private func duration(_ value: String) -> some View {
    let parts = value.split(separator: " ")
    let first = part(parts[0])
    let full = parts.count == 2 ? Text("\(first) \(part(parts[1]))") : first
    return ViewThatFits(in: .horizontal) {
      if let suffix {
        Text("\(full) \(suffix)")
      }
      if parts.count == 2 {
        CareTimeScaleFloor { full }
      }
      // Keep even unusually large whole-hour values intact.
      first
        .minimumScaleFactor(parts[0].hasSuffix("h") ? 0.1 : 0.78)
    }
    .font(.system(size: size, weight: .bold, design: .rounded))
    .lineLimit(1)
  }

  private func part(_ value: Substring) -> Text {
    let unit = Text(String(value.suffix(1)))
      .font(.system(size: size * Pebble.Widget.hero.unitScale, weight: .bold, design: .rounded))
    return Text("\(String(value.dropLast()))\(unit)")
  }
}

// ViewThatFits checks ideal width before Text can scale. Offer the scale floor as
// the fit width, but lay out the original Text with the actual available width.
private struct CareTimeScaleFloor: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideal = subviews[0].sizeThatFits(.unspecified)
    let width = min(proposal.width ?? ceil(ideal.width * 0.78), ideal.width)
    let fitted = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    return CGSize(width: width, height: fitted.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }

  func explicitAlignment(
    of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
    subviews: Subviews, cache: inout ()
  ) -> CGFloat? {
    subviews[0].dimensions(in: ProposedViewSize(bounds.size))[guide]
  }
}
