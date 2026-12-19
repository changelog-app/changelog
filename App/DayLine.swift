import Core
import SwiftUI

struct DayLine: View {
  let day: TimelineDay
  let now: Date
  let runningIDs: Set<UUID>
  let runningStart: Date?
  let estimate: NextFeedEstimate
  let selectedID: UUID?
  let title: String
  let summary: String
  let onMark: (DayLineModel.Mark) -> Void

  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let model = DayLineModel(window: day.window, entries: day.marks, runningIDs: runningIDs)
    let estimateDate = model.estimate(estimate, isCurrent: day.isCurrent)
    let split =
      day.isTonight
      ? calendar.startOfDay(for: day.window.upperBound)
      : calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day.window.lowerBound)
    let canFold = split.map { $0 > day.window.lowerBound && $0 < day.window.upperBound } ?? false
    Group {
      if typeSize.isAccessibilitySize, canFold, let split {
        VStack(spacing: 0) {
          plot(
            day.window.lowerBound..<split, label: day.isTonight ? "PM" : "AM",
            estimateDate: estimateDate)
          plot(
            split..<day.window.upperBound, label: day.isTonight ? "AM" : "PM",
            estimateDate: estimateDate)
        }
      } else {
        plot(day.window, estimateDate: estimateDate)
      }
    }
    .privacySensitive()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(day.isTonight ? Text("Tonight") : Text("Day line, \(title)"))
    .accessibilityValue(spokenSummary(lastFeed: model.lastFeed, estimate: estimateDate))
    .accessibilityIdentifier("timelineDayLine")
  }

  private func plot(
    _ window: Range<Date>, label: LocalizedStringKey? = nil, estimateDate: Date?
  ) -> some View {
    let model = DayLineModel(window: window, entries: day.marks, runningIDs: runningIDs)
    return HStack(spacing: 6) {
      if let label {
        Text(label)
          .font(.caption.bold())
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .foregroundStyle(palette.textSecondary)
          .frame(width: Pebble.DayLine.rowLabelWidth, alignment: .leading)
      }
      DayLinePlot(
        model: model, now: day.isCurrent ? now : nil, estimate: estimateDate,
        runningStart: day.isCurrent ? runningStart : nil, selectedID: selectedID,
        folded: label != nil, onMark: onMark)
    }
  }

  private func spokenSummary(lastFeed: Date?, estimate: Date?) -> String {
    var value = summary
    if let lastFeed {
      value += " " + String(localized: "Last feed \(time(lastFeed)).")
    }
    if let estimate {
      value += " " + String(localized: "Next feed estimate: around \(time(estimate)).")
    }
    return value
  }

  private func time(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))
  }
}

private struct DayLinePlot: View {
  let model: DayLineModel
  let now: Date?
  let estimate: Date?
  let runningStart: Date?
  let selectedID: UUID?
  let folded: Bool
  let onMark: (DayLineModel.Mark) -> Void

  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric(relativeTo: .caption) private var captionSize = 12
  @ScaledMetric(relativeTo: .caption2) private var caption2Size = 11

  private var feedChip: CGFloat {
    folded ? Pebble.DayLine.accessibilityFeedChip : Pebble.DayLine.feedChip
  }
  private var diaperChip: CGFloat {
    folded ? Pebble.DayLine.accessibilityDiaperChip : Pebble.DayLine.diaperChip
  }
  private var axis: CGFloat { folded ? 34 : 32 }
  private var inset: CGFloat { feedChip / 2 + 2 }
  private var runColor: Color { mode == .night ? palette.timer : palette.runBar }

  var body: some View {
    GeometryReader { geometry in
      let width = max(0, geometry.size.width - 2 * inset)
      let marks = model.marks(width: width, feedChip: feedChip, diaperChip: diaperChip)
      let hours = model.clockHours(calendar: calendar)
      ZStack(alignment: .topLeading) {
        Canvas { context, _ in
          draw(in: context, width: width, marks: marks, hours: hours)
          drawLabels(in: context, width: width, plotWidth: geometry.size.width)
        }
        ForEach(marks) { mark in
          chip(mark)
            .position(x: inset + mark.position, y: chipY(mark.lane))
            .zIndex(mark.isRunning || mark.id == selectedID ? 1 : 0)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        SpatialTapGesture().onEnded { tap in
          let lane: DayLineModel.Lane = tap.location.y < axis ? .feed : .diaper
          let mark = DayLineModel.hit(
            marks, x: tap.location.x - inset, lane: lane, slop: Pebble.DayLine.hitSlop)
          if let mark {
            onMark(mark)
          }
        })
    }
    .frame(height: folded ? Pebble.DayLine.accessibilityHeight : Pebble.DayLine.height)
  }

  private func drawLabels(in context: GraphicsContext, width: CGFloat, plotWidth: CGFloat) {
    let fontSize = min(folded ? captionSize : caption2Size, Pebble.DayLine.labelMax)
    func resolve(_ text: Text, isNow: Bool = false) -> GraphicsContext.ResolvedText {
      var label = context.resolve(
        text.font(.system(size: fontSize, weight: isNow ? .bold : .regular)))
      label.shading = .color(isNow ? palette.textPrimary : palette.textSecondary)
      return label
    }
    func candidate(_ date: Date, text: GraphicsContext.ResolvedText) -> DayLineModel.AxisCandidate {
      let size = text.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
      return DayLineModel.AxisCandidate(
        date: date, centerX: Double(x(date, width: width)), width: Double(size.width))
    }
    let nowText = resolve(Text("now"), isNow: true)
    let nowCandidate = now.map { candidate($0, text: nowText) }
    let format = Date.FormatStyle(timeZone: calendar.timeZone).hour()
    let hours = model.axisLabelHours(calendar: calendar, folded: folded)
    let hourText = Dictionary(
      uniqueKeysWithValues: hours.map { ($0, resolve(Text($0.formatted(format)))) })
    let labels = model.axisLabels(
      candidates: hourText.map { candidate($0.key, text: $0.value) },
      now: nowCandidate, width: Double(plotWidth), gap: 4)
    for label in labels {
      let point = CGPoint(x: CGFloat(label.centerX), y: folded ? 82 : 72)
      switch label.kind {
      case .now: context.draw(nowText, at: point)
      case .hour(let date):
        if let text = hourText[date] { context.draw(text, at: point) }
      }
    }
  }

  private func x(_ date: Date, width: CGFloat) -> CGFloat {
    inset + min(1, max(0, model.fraction(at: date))) * width
  }

  private func chipY(_ lane: DayLineModel.Lane) -> CGFloat {
    let offset = (lane == .feed ? feedChip : diaperChip) / 2 + Pebble.DayLine.lift
    return axis + (lane == .feed ? -offset : offset)
  }

  private func chip(_ mark: DayLineModel.Mark) -> some View {
    let diameter = mark.lane == .feed ? feedChip : diaperChip
    let fill = mark.isRunning ? palette.stopFill : palette.chipFill
    let glyph = mark.isRunning ? palette.stopLabel : palette.chipGlyph
    return ZStack {
      if mark.count > 1 {
        Circle().fill(fill).offset(x: diameter * 0.18)
      }
      Circle().fill(fill)
      if mark.count > 1 {
        Text(mark.count.formatted())
          .font(.system(size: diameter * 0.56, weight: .heavy))
      } else {
        mark.entry.value.timelineGlyph.resizable().scaledToFit()
          .frame(width: diameter * 0.62, height: diameter * 0.62)
      }
    }
    .foregroundStyle(glyph)
    .frame(width: diameter, height: diameter)
    .overlay {
      Circle().strokeBorder(
        mark.id == selectedID
          ? palette.textPrimary
          : mark.isRunning && mode == .night
            ? palette.stopLabel
            : contrast == .increased
              ? palette.estimateOutline(for: contrast)
              : palette.surfaceRecessed,
        lineWidth: mark.id == selectedID
          ? Pebble.TimelineDayHeader.selectedRing
          : contrast == .increased && !(mark.isRunning && mode == .night) ? 1 : Pebble.DayLine.ring)
    }
  }

  private func stroke(
    _ start: CGPoint, _ end: CGPoint, _ color: Color, _ weight: CGFloat,
    in context: GraphicsContext, dash: [CGFloat] = []
  ) {
    var path = Path()
    path.move(to: start)
    path.addLine(to: end)
    context.stroke(
      path, with: .color(color),
      style: StrokeStyle(lineWidth: weight, lineCap: .round, dash: dash))
  }

  private func drawNightBands(in context: GraphicsContext, width: CGFloat, hours: [Date]) {
    let bandEdges =
      [model.window.lowerBound]
      + hours.filter { [6, 20].contains(calendar.component(.hour, from: $0)) }
      + [model.window.upperBound]
    for (left, right) in zip(bandEdges, bandEdges.dropFirst()) {
      let hour = calendar.component(.hour, from: left)
      guard hour < 6 || hour >= 20 else { continue }
      let rect = CGRect(
        x: x(left, width: width), y: 0, width: x(right, width: width) - x(left, width: width),
        height: 2 * axis)
      context.fill(
        Path(roundedRect: rect, cornerRadius: 5),
        with: .color(palette.separator.opacity(mode == .light ? 0.55 : 0.7)))
    }
  }

  private func draw(
    in context: GraphicsContext, width: CGFloat, marks: [DayLineModel.Mark], hours: [Date]
  ) {
    func point(_ date: Date, y vertical: CGFloat) -> CGPoint {
      CGPoint(x: x(date, width: width), y: vertical)
    }
    let start = model.window.lowerBound
    let end = model.window.upperBound
    let present = now ?? end
    drawNightBands(in: context, width: width, hours: hours)
    let axisColor = contrast == .increased ? palette.textSecondary.opacity(0.6) : palette.separator
    if present > start {
      stroke(point(start, y: axis), point(present, y: axis), axisColor, 2, in: context)
    }
    if present < end {
      stroke(
        point(present, y: axis), point(end, y: axis),
        palette.estimateOutline(for: contrast).opacity(0.8), 1.2, in: context, dash: [2, 3])
    }
    for hour in hours {
      stroke(
        point(hour, y: axis - 2.5), point(hour, y: axis + 2.5),
        palette.textSecondary.opacity(hour > present ? 0.2 : 0.4), 1.1, in: context)
    }
    for mark in marks {
      let location = inset + mark.position
      let color: Color
      if mark.isRunning, case .nursing = mark.entry.value {
        color = runColor
      } else {
        color = palette.separator
      }
      stroke(
        CGPoint(x: location, y: axis), CGPoint(x: location, y: chipY(mark.lane)), color, 1.4,
        in: context)
    }
    if let runningStart, let now, runningStart <= now, runningStart < end, now >= start {
      stroke(
        point(runningStart, y: axis), point(now, y: axis), runColor, max(4, feedChip * 0.3),
        in: context)
    }
    drawTimeMarkers(in: context, width: width)
  }

  private func drawTimeMarkers(in context: GraphicsContext, width: CGFloat) {
    func circle(_ center: CGPoint, radius: CGFloat) -> Path {
      Path(
        ellipseIn: CGRect(
          x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }
    if let estimate, model.window.contains(estimate) {
      let center = CGPoint(x: x(estimate, width: width), y: chipY(.feed))
      let color = contrast == .increased ? palette.textSecondary : palette.dayLineEstimate
      let dash: [CGFloat] = [2.6, 2]
      stroke(CGPoint(x: center.x, y: axis), center, color, 1.4, in: context, dash: dash)
      let marker = circle(center, radius: (feedChip - 1.5) / 2)
      context.fill(marker, with: .color(palette.surfaceRecessed))
      context.stroke(marker, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: dash))
    }
    if let now, model.window.contains(now) {
      let center = CGPoint(x: x(now, width: width), y: axis)
      let radius = max(3, feedChip * 0.18)
      context.fill(
        circle(center, radius: radius + Pebble.DayLine.ring),
        with: .color(palette.surfaceRecessed))
      context.fill(
        circle(center, radius: radius),
        with: .color(runningStart == nil ? palette.textPrimary : runColor))
    }
  }
}
