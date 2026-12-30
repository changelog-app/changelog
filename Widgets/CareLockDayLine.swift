import Core
import SwiftUI

struct CareLockDayLine: View {
  let now: Date
  let marks: [WidgetSnapshot.Mark]
  let running: Date?
  let estimate: EstimateMarker?
  let axisOnly: Bool
  let ticks: Bool

  @Environment(\.calendar) private var calendar
  private let style = Pebble.Widget.lockLine
  private var window: DayLineWindow { DayLineWindow(now: now) }

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let middle = proxy.size.height / 2
      let current = width * window.fraction(for: now)
      ZStack {
        axis(width: width, y: middle, current: current)
        if !axisOnly {
          if estimate == .now { aroundNow.position(x: current, y: middle) }
          let lanes = DayLineWindow.lanes(marks)
          lane(lanes.feeds, above: true, width: width, axis: middle)
          lane(lanes.diapers, above: false, width: width, axis: middle)
          if let running, running <= now {
            session(running, width: width, axis: middle, current: current)
          }
          if case .time(let estimate) = estimate {
            estimateMarker(at: width * window.fraction(for: estimate), axis: middle)
          }
        }
        circle(radius: style.nowRadius, ink: .primary).widgetLayoutMark(.mark, "now")
          .position(x: current, y: middle)
      }
    }
    .padding(.horizontal, style.inset)
    .frame(minHeight: 22, idealHeight: style.height, maxHeight: style.height)
  }

  private var hours: [Date] {
    guard let first = calendar.dateInterval(of: .hour, for: window.start)?.end else { return [] }
    return Array(stride(from: first, through: window.end, by: 3600))
  }

  private func axis(width: CGFloat, y middle: CGFloat, current: CGFloat) -> some View {
    Canvas { context, _ in
      if !axisOnly && ticks {
        for date in hours {
          let tick = width * window.fraction(for: date)
          let half = style.tickHeight / 2
          context.stroke(
            stem(at: tick, from: middle - half, to: middle + half),
            with: .foreground, lineWidth: style.stemWidth)
        }
      }
      context.stroke(
        segment(from: 0, to: current, at: middle), with: .foreground,
        style: StrokeStyle(lineWidth: style.pastWidth, lineCap: .round))
      context.stroke(
        segment(from: current, to: width, at: middle), with: .foreground,
        style: StrokeStyle(lineWidth: style.futureWidth, dash: style.futureDash))
    }
    .foregroundStyle(.tertiary)
    .background { Color.clear.frame(height: style.tickHeight).widgetLayoutMark(.mark, "axis") }
  }

  private func lane(
    _ marks: [WidgetSnapshot.Mark], above: Bool, width: CGFloat, axis: CGFloat
  ) -> some View {
    let radius = above ? style.feedRadius : style.diaperRadius
    let center = axis + (above ? -1 : 1) * (radius + style.lift)
    let clusters = window.clusters(marks, width: width, chip: style.feedRadius * 2)
    return ForEach(clusters.indices, id: \.self) { index in
      dot(
        above ? .feed : .diaper, at: width * clusters[index].fraction, axis: axis, center: center,
        radius: radius)
    }
  }

  @ViewBuilder private func session(
    _ running: Date, width: CGFloat, axis: CGFloat, current: CGFloat
  ) -> some View {
    let start = width * window.fraction(for: running)
    Capsule().fill(.primary)
      .frame(width: current - start + style.runningWidth, height: style.runningWidth)
      .widgetLayoutMark(.mark, "session")
      .position(x: (start + current) / 2, y: axis)
    if running >= window.start {
      // The shortest line leaves less than the full lift above this larger dot.
      let lift = min(style.lift, axis - style.runningRadius * 2)
      dot(
        .session, at: start, axis: axis, center: axis - lift - style.runningRadius,
        radius: style.runningRadius)
    }
  }

  private enum Dot: String {
    case feed, diaper, session

    var ink: HierarchicalShapeStyle { self == .diaper ? .secondary : .primary }
  }

  private func dot(
    _ dot: Dot, at position: CGFloat, axis: CGFloat, center: CGFloat, radius: CGFloat
  ) -> some View {
    ZStack {
      stem(at: position, from: axis, to: center).stroke(dot.ink, lineWidth: style.stemWidth)
        .widgetLayoutMark(.detail, "\(dot.rawValue) stem")
      circle(radius: radius, ink: dot.ink).widgetLayoutMark(.mark, "\(dot.rawValue) entry")
        .position(x: position, y: center)
    }
  }

  private func circle(radius: CGFloat, ink: HierarchicalShapeStyle) -> some View {
    Circle().fill(ink).frame(width: radius * 2, height: radius * 2)
  }

  private func estimateMarker(at position: CGFloat, axis: CGFloat) -> some View {
    let radius = style.estimateRadius
    let center = axis - style.lift - radius
    let dash = StrokeStyle(lineWidth: style.estimateWidth, dash: style.estimateDash)
    return ZStack {
      stem(at: position, from: axis, to: center + radius).stroke(.secondary, style: dash)
        .widgetLayoutMark(.detail, "estimate stem")
      Circle().strokeBorder(.secondary, style: dash)
        .frame(width: radius * 2, height: radius * 2).widgetLayoutMark(.mark, "estimate")
        .position(x: position, y: center)
    }
  }

  private var aroundNow: some View {
    Circle().strokeBorder(
      .secondary, style: StrokeStyle(lineWidth: style.estimateWidth, dash: style.estimateDash)
    )
    .frame(width: style.aroundNowRing, height: style.aroundNowRing)
    .widgetLayoutMark(.mark, "around now")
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
