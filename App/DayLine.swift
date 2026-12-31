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
  @ScaledMetric(relativeTo: .caption) private var captionSize = 12
  @ScaledMetric(relativeTo: .caption2) private var caption2Size = 11

  var body: some View {
    let model = DayLineModel(window: day.window, entries: day.marks, runningIDs: runningIDs)
    let marker = model.estimateMarker(estimate, isCurrent: day.isCurrent, now: now)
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
            marker: marker)
          plot(
            split..<day.window.upperBound, label: day.isTonight ? "AM" : "PM",
            marker: marker)
        }
      } else {
        plot(day.window, marker: marker)
      }
    }
    .privacySensitive()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(day.isTonight ? Text("Tonight") : Text("Day line, \(title)"))
    .accessibilityValue(spokenSummary(lastFeed: model.lastFeed, estimate: marker))
    .accessibilityIdentifier("timelineDayLine")
  }

  private func plot(
    _ window: Range<Date>, label: LocalizedStringKey? = nil, marker: EstimateMarker?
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
        model: model, now: day.isCurrent ? now : nil, marker: marker,
        runningStart: day.isCurrent ? runningStart : nil, selectedID: selectedID,
        axis: .day(folded: label != nil), size: size(folded: label != nil), onMark: onMark)
    }
  }

  private func size(folded: Bool) -> DayLinePlot.Size {
    let feedChip = folded ? Pebble.DayLine.accessibilityFeedChip : Pebble.DayLine.feedChip
    return DayLinePlot.Size(
      feedChip: feedChip,
      diaperChip: folded ? Pebble.DayLine.accessibilityDiaperChip : Pebble.DayLine.diaperChip,
      lift: Pebble.DayLine.lift, inset: feedChip / 2 + 2, axis: folded ? 34 : 32,
      label: min(folded ? captionSize : caption2Size, Pebble.DayLine.labelMax),
      labelY: folded ? 82 : 72,
      height: folded ? Pebble.DayLine.accessibilityHeight : Pebble.DayLine.height)
  }

  private func spokenSummary(lastFeed: Date?, estimate: EstimateMarker?) -> String {
    var value = summary
    if let lastFeed {
      value += " " + String(localized: "Last feed \(time(lastFeed)).")
    }
    switch estimate {
    case .time(let date):
      value += " " + String(localized: "Next feed estimate: around \(time(date)).")
    case .now:
      value += " " + String(localized: "Next feed estimate: around now.")
    case nil: break
    }
    return value
  }

  private func time(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))
  }
}

struct DayLinePlot: View {
  struct Size {
    let feedChip: CGFloat
    let diaperChip: CGFloat
    let lift: CGFloat
    let inset: CGFloat
    let axis: CGFloat
    let label: CGFloat
    let labelY: CGFloat
    let height: CGFloat
  }

  /// Which hours get a mark and a label.
  enum Axis {
    case day(folded: Bool)
    case recent(RecentLine)
  }

  let model: DayLineModel
  let now: Date?
  let marker: EstimateMarker?
  let runningStart: Date?
  let selectedID: UUID?
  let axis: Axis
  let size: Size
  var showsDiaperKind = false
  var onMark: (DayLineModel.Mark) -> Void = { _ in }

  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  private var feedChip: CGFloat { size.feedChip }
  private var diaperChip: CGFloat { size.diaperChip }
  private var axisY: CGFloat { size.axis }
  private var inset: CGFloat { size.inset }

  private var hours: [Date] {
    switch axis {
    case .day: model.clockHours(calendar: calendar)
    case .recent(let line): line.hours(calendar: calendar)
    }
  }

  private var labelHours: [Date] {
    switch axis {
    case .day(let folded): model.axisLabelHours(calendar: calendar, folded: folded)
    case .recent(let line): line.labelHours(calendar: calendar)
    }
  }

  var body: some View {
    GeometryReader { geometry in
      let width = max(0, geometry.size.width - 2 * inset)
      let marks = model.marks(width: width, feedChip: feedChip, diaperChip: diaperChip)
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
          let lane: DayLineModel.Lane = tap.location.y < axisY ? .feed : .diaper
          let mark = DayLineModel.hit(
            marks, x: tap.location.x - inset, lane: lane, slop: Pebble.DayLine.hitSlop)
          if let mark {
            onMark(mark)
          }
        })
    }
    .frame(height: size.height)
  }

  private func drawLabels(in context: GraphicsContext, width: CGFloat, plotWidth: CGFloat) {
    func resolve(_ text: Text, isNow: Bool = false) -> GraphicsContext.ResolvedText {
      var label = context.resolve(
        text.font(.system(size: size.label, weight: isNow ? .bold : .regular)))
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
    let hourText = Dictionary(
      uniqueKeysWithValues: labelHours.map { ($0, resolve(Text($0.formatted(format)))) })
    let candidates = hourText.map { candidate($0.key, text: $0.value) }
    let labels =
      if case .recent(let line) = axis, let nowCandidate {
        line.axisLabels(
          candidates: candidates, now: nowCandidate, width: Double(plotWidth), gap: 4)
      } else {
        model.axisLabels(
          candidates: candidates, now: nowCandidate, width: Double(plotWidth), gap: 4)
      }
    for label in labels {
      let point = CGPoint(x: CGFloat(label.centerX), y: size.labelY)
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
    let offset = (lane == .feed ? feedChip : diaperChip) / 2 + size.lift
    return axisY + (lane == .feed ? -offset : offset)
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
        mark.entry.shownValue.dayLineGlyph(diaperKind: showsDiaperKind).resizable().scaledToFit()
          .frame(width: diameter * 0.62, height: diameter * 0.62)
      }
    }
    .foregroundStyle(glyph)
    .frame(width: diameter, height: diameter)
    .overlay {
      Circle().strokeBorder(
        mark.id == selectedID
          ? palette.textPrimary
          : contrast == .increased
            ? palette.estimateOutline(for: contrast)
            : palette.background,
        lineWidth: mark.id == selectedID
          ? Pebble.TimelineDayHeader.selectedRing
          : contrast == .increased ? 1 : Pebble.DayLine.ring)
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

  private func draw(
    in context: GraphicsContext, width: CGFloat, marks: [DayLineModel.Mark], hours: [Date]
  ) {
    func point(_ date: Date, y vertical: CGFloat) -> CGPoint {
      CGPoint(x: x(date, width: width), y: vertical)
    }
    let start = model.window.lowerBound
    let end = model.window.upperBound
    let present = now ?? end
    let axisColor = contrast == .increased ? palette.textSecondary.opacity(0.6) : palette.separator
    if present > start {
      stroke(point(start, y: axisY), point(present, y: axisY), axisColor, 2, in: context)
    }
    if present < end {
      stroke(
        point(present, y: axisY), point(end, y: axisY),
        palette.estimateOutline(for: contrast).opacity(0.8), 1.2, in: context, dash: [2, 3])
    }
    for hour in hours {
      stroke(
        point(hour, y: axisY - 2.5), point(hour, y: axisY + 2.5),
        palette.textSecondary.opacity(hour > present ? 0.2 : 0.4), 1.1, in: context)
    }
    for mark in marks {
      let location = inset + mark.position
      let color: Color
      if mark.isRunning, case .nursing = mark.entry.value {
        color = palette.runBar
      } else {
        color = palette.separator
      }
      stroke(
        CGPoint(x: location, y: axisY), CGPoint(x: location, y: chipY(mark.lane)), color, 1.4,
        in: context)
    }
    if let runningStart, let now, runningStart <= now, runningStart < end, now >= start {
      stroke(
        point(runningStart, y: axisY), point(now, y: axisY), palette.runBar, max(4, feedChip * 0.3),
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
    let color = contrast == .increased ? palette.textSecondary : palette.dayLineEstimate
    let dash: [CGFloat] = [2.6, 2]
    if case .time(let estimate) = marker, model.window.contains(estimate) {
      let center = CGPoint(x: x(estimate, width: width), y: chipY(.feed))
      stroke(CGPoint(x: center.x, y: axisY), center, color, 1.4, in: context, dash: dash)
      let chip = circle(center, radius: (feedChip - 1.5) / 2)
      context.fill(chip, with: .color(palette.background))
      context.stroke(chip, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: dash))
    }
    if let now, model.window.contains(now) {
      let center = CGPoint(x: x(now, width: width), y: axisY)
      let radius = max(3, feedChip * 0.18)
      context.fill(
        circle(center, radius: radius + Pebble.DayLine.ring),
        with: .color(palette.background))
      context.fill(
        circle(center, radius: radius),
        with: .color(runningStart == nil ? palette.textPrimary : palette.runBar))
      if marker == .now {
        context.stroke(
          circle(center, radius: (Pebble.DayLine.aroundNowRing - 1.5) / 2), with: .color(color),
          style: StrokeStyle(lineWidth: 1.5, dash: dash))
      }
    }
  }
}
