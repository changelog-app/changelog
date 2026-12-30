import Charts
import Core
import SwiftUI

/// Fill and words tell the parts apart, not color alone.
struct TrendsMark: View {
  enum Style { case solid, striped, outlined }

  let style: Style
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Pebble.Size.Trends.columnRadius)
    switch style {
    case .solid: shape.fill(palette.runBar)
    case .striped:
      shape.fill(ImagePaint(image: stripes))
        .overlay { shape.strokeBorder(palette.textSecondary, lineWidth: 1.5) }
    case .outlined: shape.strokeBorder(palette.textPrimary, lineWidth: Pebble.Size.Trends.outline)
    }
  }

  private var stripes: Image {
    let side = Pebble.Size.Trends.stripe
    return Image(size: CGSize(width: side, height: side)) { context in
      var path = Path()
      for offset in [-side, 0, side] {
        path.move(to: CGPoint(x: offset - 1, y: side + 1))
        path.addLine(to: CGPoint(x: offset + side + 1, y: -1))
      }
      context.stroke(path, with: .color(palette.textSecondary), lineWidth: side / 3)
    }
  }
}

struct TrendsColumn: Identifiable {
  struct Part {
    let name: String
    let style: TrendsMark.Style
    let value: Double
  }

  let id: Int
  let parts: [Part]
  var total: Double { parts.reduce(0) { $0 + $1.value } }

  /// Bottom to top.
  static func parts(
    _ category: TrendsCategory, values: TrendsValues, text: TrendsText
  ) -> [Part] {
    switch category {
    case .feeding:
      [
        Part(name: "Breast milk", style: .solid, value: text.displayed(values.breastMilk)),
        Part(name: "Formula", style: .striped, value: text.displayed(values.formula)),
        Part(name: "Unknown", style: .outlined, value: text.displayed(values.unknownMilk)),
      ]
    case .diapers:
      [
        Part(name: "Wet", style: .solid, value: Double(values.wet)),
        Part(name: "Mixed", style: .outlined, value: Double(values.mixed)),
        Part(name: "Dirty", style: .striped, value: Double(values.dirty)),
      ]
    case .pumping:
      [Part(name: "Pumped", style: .solid, value: text.displayed(values.pumped))]
    case .growth: []
    }
  }
}

/// One position per day, with the days below and the scale on the right.
struct TrendsChart: View {
  struct Point: Identifiable {
    let id: UUID
    /// In days from the start of the period.
    let position: Double
    let value: Double
  }

  /// One line of the WHO growth standards: positions in days, values on the scale.
  typealias Curve = [CGPoint]

  let period: TrendsPeriod
  let columns: [TrendsColumn]
  /// Growth only.
  let points: [Point]
  /// Growth with percentiles only.
  var curves: [Curve] = []
  let scale: TrendsScale
  /// Pounds and ounces instead of a bare number.
  var showsPounds = false
  var unit = ""
  let selected: Int?
  let text: TrendsText
  let select: (Int) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .footnote) private var dateWidth = Pebble.Size.Trends.dateWidth
  @ScaledMetric(relativeTo: .footnote) private var timeLabelWidth =
    Pebble.Size.Trends.timeLabelWidth
  private typealias Size = Pebble.Size.Trends
  private var count: Int { period.days.count }
  private var stacked: Bool { typeSize.isAccessibilitySize }
  private var labelHeight: CGFloat { stacked ? 56 : Size.dayLabelHeight }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      GeometryReader { geometry in
        let dayWidth = geometry.size.width / CGFloat(count)
        VStack(spacing: 0) {
          plot(dayWidth: dayWidth).frame(height: Size.plotHeight)
          labels(dayWidth: dayWidth).frame(height: labelHeight)
        }
        .contentShape(Rectangle())
        .gesture(
          SpatialTapGesture().onEnded { tap in
            select(day(at: tap.location.x, dayWidth: dayWidth))
          })
      }
      if !stacked || !curves.isEmpty { axis }
    }
    .frame(height: Size.plotHeight + labelHeight)
  }

  /// In all time a day is too narrow to hit: near a reading, its day.
  private func day(at location: CGFloat, dayWidth: CGFloat) -> Int {
    let position = Double(location / dayWidth)
    let nearest =
      period.span == .allTime
      ? points.map(\.position).min { abs($0 - position) < abs($1 - position) }
        .flatMap { abs($0 - position) * dayWidth <= Pebble.Size.minTapTarget / 2 ? $0 : nil }
      : nil
    return min(max(Int(nearest ?? position), 0), count - 1)
  }

  private func plot(dayWidth: CGFloat) -> some View {
    Chart {
      ForEach([scale.top, scale.middle], id: \.self) { line in
        RuleMark(y: .value("Grid", line)).foregroundStyle(palette.separator)
          .lineStyle(StrokeStyle(lineWidth: 1))
      }
      ForEach(points) { point in
        LineMark(x: .value("Day", point.position), y: .value("Reading", point.value))
          .foregroundStyle(palette.runBar)
          .lineStyle(StrokeStyle(lineWidth: Size.lineWidth, lineJoin: .round))
      }
      ForEach(points) { point in
        PointMark(x: .value("Day", point.position), y: .value("Reading", point.value))
          .symbol {
            Circle().fill(palette.background)
              .strokeBorder(palette.runBar, lineWidth: Size.lineWidth)
              .frame(width: Size.dot, height: Size.dot)
          }
      }
    }
    .chartXScale(domain: 0...Double(count), range: .plotDimension(padding: 0))
    .chartYScale(domain: scale.bottom...scale.top, range: .plotDimension(padding: 0))
    .chartXAxis(.hidden)
    .chartYAxis(.hidden)
    .chartLegend(.hidden)
    .chartBackground { proxy in
      Path { path in
        for curve in curves {
          path.addLines(
            curve.map { CGPoint(x: $0.x * dayWidth, y: proxy.position(forY: Double($0.y)) ?? 0) })
        }
      }
      .stroke(palette.textSecondary, lineWidth: Size.curveWidth)
    }
    .chartOverlay { proxy in bars(dayWidth: dayWidth, in: proxy) }
    .background(alignment: .bottomLeading) {
      selection(dayWidth: dayWidth) { $0.fill(palette.chipFill) }
    }
    .overlay(alignment: .bottomLeading) {
      selection(dayWidth: dayWidth) {
        $0.strokeBorder(palette.chipGlyph, lineWidth: Size.outline)
      }
    }
    .overlay(alignment: .bottom) { palette.textSecondary.frame(height: 1) }
  }

  @ViewBuilder private func selection(
    dayWidth: CGFloat, style: (RoundedRectangle) -> some View
  ) -> some View {
    if let selected {
      let width = period.span == .allTime ? max(dayWidth, Size.columnWidth) : dayWidth
      style(RoundedRectangle(cornerRadius: Size.selectionRadius))
        .frame(width: width, height: selectionHeight(selected))
        .offset(x: (CGFloat(selected) + 0.5) * dayWidth - width / 2)
    }
  }

  /// A month outlines the column. A week, or a day without one, outlines the full height.
  private func selectionHeight(_ index: Int) -> CGFloat {
    let total = columns.isEmpty ? 0 : columns[index].total
    guard period.span == .month, total > 0 else { return Size.plotHeight }
    return min(Size.plotHeight, Size.plotHeight * total / scale.top + Size.outline)
  }

  /// Drawn over the chart on its scale: a `BarMark` can't have an outline.
  private func bars(dayWidth: CGFloat, in proxy: ChartProxy) -> some View {
    let width = period.span == .week ? Size.columnWidth : dayWidth - Size.monthColumnGap
    return ZStack {
      ForEach(columns) { column in
        ForEach(Array(column.parts.enumerated()), id: \.offset) { index, part in
          let bottom = column.parts[..<index].reduce(0) { $0 + $1.value }
          let low = proxy.position(forY: bottom) ?? 0
          let high = proxy.position(forY: bottom + part.value) ?? 0
          if part.value > 0 {
            TrendsMark(style: part.style)
              .frame(width: width, height: max(low - high, 1))
              .position(x: (CGFloat(column.id) + 0.5) * dayWidth, y: (low + high) / 2)
          }
        }
      }
    }
  }

  @ViewBuilder private func labels(dayWidth: CGFloat) -> some View {
    if period.span == .allTime {
      timeLabels(dayWidth: dayWidth)
    } else {
      dayLabels(dayWidth: dayWidth)
    }
  }

  /// The start and today end at the edges, months are centered on their first day.
  private func timeLabels(dayWidth: CGFloat) -> some View {
    let width = dayWidth * CGFloat(count)
    let labels = text.timeLabels(period, width: width, labelWidth: timeLabelWidth)
    return ZStack {
      ForEach(labels, id: \.day) { label in
        let edge: Alignment? =
          label.day == count - 1 ? .trailing : label.day == 0 ? .leading : nil
        Text(label.text)
          .font(Pebble.TypeStyle.meta)
          .foregroundStyle(palette.textSecondary)
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .fixedSize()
          .frame(width: edge == nil ? nil : width, alignment: edge ?? .center)
          .position(
            x: edge == nil ? (CGFloat(label.day) + 0.5) * dayWidth : width / 2, y: labelHeight / 2)
      }
    }
  }

  private func dayLabels(dayWidth: CGFloat) -> some View {
    ZStack {
      ForEach(labeledDays(dayWidth: dayWidth), id: \.self) { index in
        let day = period.days[index]
        let number = text.calendar.component(.day, from: day).formatted()
        let active = stacked && index == selected
        Text(period.span == .week && !stacked ? text.weekday(day) : number)
          .font(Pebble.TypeStyle.meta)
          .fontWeight(active ? .heavy : nil)
          .underline(active)
          .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .fixedSize()
          .position(x: (CGFloat(index) + 0.5) * dayWidth, y: labelHeight / 2)
      }
    }
  }

  private func labeledDays(dayWidth: CGFloat) -> [Int] {
    guard period.span == .month else { return Array(0..<count) }
    let step = stacked ? 10 : 5
    let last = count - 1
    return stride(from: 0, to: last, by: step).filter {
      last - $0 > step / 2 && CGFloat(last - $0) * dayWidth >= dateWidth
    } + [last]
  }

  private var axis: some View {
    VStack(alignment: .trailing, spacing: 0) {
      ForEach(Array(scale.labels.enumerated()), id: \.offset) { index, label in
        if index > 0 { Spacer(minLength: 0) }
        Text(hasValues ? tick(label, unit: index == 0) : " ")
          .font(Pebble.TypeStyle.trendsScale)
          .dynamicTypeSize(...DynamicTypeSize.xLarge)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .frame(height: 18)
      }
    }
    .foregroundStyle(palette.textSecondary)
    .frame(
      width: wideAxis ? Size.poundsAxisWidth : Size.axisWidth, height: Size.plotHeight + 18,
      alignment: .trailing
    )
    .offset(y: -9)
  }

  private var wideAxis: Bool { showsPounds || !curves.isEmpty || period.span == .allTime }

  /// The unit stands once, at the top, beside the growth curves.
  private func tick(_ value: Double, unit: Bool) -> String {
    guard !showsPounds else { return text.tick(value) }
    let number = value.formatted(.number.precision(.fractionLength(0...2)))
    return unit && !curves.isEmpty ? [number, self.unit].joined(separator: " ") : number
  }

  private var hasValues: Bool { !points.isEmpty || columns.contains { $0.total > 0 } }
}
