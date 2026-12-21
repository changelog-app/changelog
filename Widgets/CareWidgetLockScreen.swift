import Core
import SwiftUI

struct CareWidgetLockScreen: View {
  let content: CareWidgetContent
  let now: Date

  @ScaledMetric(relativeTo: .title3) private var heroSize = 19.0
  @ScaledMetric(relativeTo: .caption) private var statusSize = 12.0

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
        ViewThatFits {
          layout(ticks: true, glyphs: true)
          layout(ticks: false, glyphs: true)
          layout(ticks: false, glyphs: false)
        }
      }
    }
    .fontDesign(.rounded)
    .monospacedDigit()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(speech)
  }

  private func layout(ticks: Bool, glyphs: Bool) -> some View {
    VStack(spacing: 2) {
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
      .frame(minHeight: 22)
      Spacer(minLength: 0)
      LockScreenDayLine(
        now: now, marks: marks, running: content.practice ? nil : running,
        estimate: content.practice ? nil : content.snapshot?.visibleEstimate(now: now),
        practice: content.practice, ticks: ticks)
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
    let diapers = marks.count { $0.kind == .diaper }
    let past = DayLineWindow(now: now).start...now
    let feeds = marks.count - diapers + (running.map(past.contains) == true ? 1 : 0)
    let counts = "\(quantity(feeds, "feed")) and \(quantity(diapers, "diaper"))"
    return "\(times) Last 12 hours: \(counts)."
  }
}

private struct LockScreenDayLine: View {
  let now: Date
  let marks: [WidgetSnapshot.Mark]
  let running: Date?
  let estimate: Date?
  let practice: Bool
  let ticks: Bool

  @Environment(\.calendar) private var calendar
  private var window: DayLineWindow { DayLineWindow(now: now) }
  private let lift = 3.2

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let middle = practice ? proxy.size.height - 4 : proxy.size.height / 2
      let current = width * window.fraction(for: now)
      ZStack(alignment: .topLeading) {
        axis(width: width, y: middle, current: current)
        if practice {
          Text("Practice").font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.primary.opacity(0.16), in: Capsule())
        } else {
          ForEach(DayLineWindow.Lane.allCases, id: \.self) { lane in
            dots(lane, width: width, axis: middle)
          }
          if let running, running <= now {
            let start = width * window.fraction(for: running)
            segment(from: start, to: current, at: middle)
              .stroke(.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            if running >= window.start {
              dot(x: start, axis: middle, y: middle - lift - 4.4, radius: 4.4, ink: .primary)
            }
          } else if let estimate {
            estimateMarker(x: width * window.fraction(for: estimate), axis: middle)
          }
        }
        Circle().fill(.primary).frame(width: 5.4, height: 5.4)
          .position(x: current, y: middle)
      }
    }
    .padding(.horizontal, 5)
    .frame(height: ticks ? 36 : 27)
  }

  private func axis(width: CGFloat, y middle: CGFloat, current: CGFloat) -> some View {
    Canvas { context, size in
      if !practice {
        let hours =
          calendar.dateInterval(of: .hour, for: window.start).map {
            Array(stride(from: $0.end, through: window.end, by: 3600))
          } ?? []
        let edges = hours.filter { [6, 20].contains(calendar.component(.hour, from: $0)) }
        var start = window.start
        var night = context
        night.opacity = 0.25
        for end in edges + [window.end] {
          let hour = calendar.component(.hour, from: start)
          if hour < 6 || hour >= 20 {
            let left = width * window.fraction(for: start)
            let right = width * window.fraction(for: end)
            let rect = CGRect(x: left, y: 0, width: right - left, height: size.height)
            night.fill(Path(roundedRect: rect, cornerRadius: 5), with: .foreground)
          }
          start = end
        }
        if ticks {
          for date in hours {
            let tick = width * window.fraction(for: date)
            context.stroke(
              stem(at: tick, from: middle - 2.5, to: middle + 2.5),
              with: .foreground, lineWidth: 1)
          }
        }
      }
      context.stroke(
        segment(from: 0, to: current, at: middle), with: .foreground,
        style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
      context.stroke(
        segment(from: current, to: width, at: middle), with: .foreground,
        style: StrokeStyle(lineWidth: 1.1, dash: [2, 3]))
    }
    .foregroundStyle(.tertiary)
  }

  private func dots(_ lane: DayLineWindow.Lane, width: CGFloat, axis: CGFloat) -> some View {
    let radius = lane == .feed ? 3.3 : 2.9
    let center = lane.center(axis: axis, radius: radius, lift: lift)
    let clusters = window.clusters(
      marks.filter { DayLineWindow.Lane(kind: $0.kind) == lane }, width: width, chip: 6.6)
    return ForEach(clusters.indices, id: \.self) { index in
      dot(
        x: width * clusters[index].fraction, axis: axis, y: center, radius: radius,
        ink: lane == .feed ? .primary : .secondary)
    }
  }

  private func dot(
    x position: CGFloat, axis: CGFloat, y center: CGFloat, radius: CGFloat,
    ink: HierarchicalShapeStyle
  ) -> some View {
    ZStack {
      stem(at: position, from: axis, to: center).stroke(ink, lineWidth: 1)
      Circle().fill(ink).frame(width: radius * 2, height: radius * 2)
        .position(x: position, y: center)
    }
  }

  private func estimateMarker(x position: CGFloat, axis: CGFloat) -> some View {
    let center = axis - lift - 3.6
    let dash = StrokeStyle(lineWidth: 1.1, dash: [2, 1.6])
    return ZStack {
      stem(at: position, from: axis, to: center + 3.6).stroke(.secondary, style: dash)
      Circle().strokeBorder(.secondary, style: dash)
        .frame(width: 7.2, height: 7.2).position(x: position, y: center)
    }
  }

  private func segment(from start: CGFloat, to end: CGFloat, at middle: CGFloat) -> Path {
    Path { path in
      path.move(to: CGPoint(x: start, y: middle))
      path.addLine(to: CGPoint(x: end, y: middle))
    }
  }

  private func stem(at position: CGFloat, from start: CGFloat, to end: CGFloat) -> Path {
    Path { path in
      path.move(to: CGPoint(x: position, y: start))
      path.addLine(to: CGPoint(x: position, y: end))
    }
  }
}
