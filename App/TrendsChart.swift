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

  let period: TrendsPeriod
  let columns: [TrendsColumn]
  /// Growth only.
  let points: [Point]
  let scale: TrendsScale
  /// Pounds and ounces instead of a bare number.
  var showsPounds = false
  let selected: Int?
  let text: TrendsText
  let select: (Int) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .footnote) private var dateWidth = Pebble.Size.Trends.dateWidth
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
            select(min(max(Int(tap.location.x / dayWidth), 0), count - 1))
          })
      }
      if !stacked { axis }
    }
    .frame(height: Size.plotHeight + labelHeight)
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
      style(RoundedRectangle(cornerRadius: Size.selectionRadius))
        .frame(width: dayWidth, height: selectionHeight(selected))
        .offset(x: CGFloat(selected) * dayWidth)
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

  private func labels(dayWidth: CGFloat) -> some View {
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
        Text(hasValues ? tick(label) : " ")
          .font(Pebble.TypeStyle.trendsScale)
          .dynamicTypeSize(...DynamicTypeSize.xLarge)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .frame(height: 18)
      }
    }
    .foregroundStyle(palette.textSecondary)
    .frame(
      width: showsPounds ? Size.poundsAxisWidth : Size.axisWidth, height: Size.plotHeight + 18,
      alignment: .trailing
    )
    .offset(y: -9)
  }

  private func tick(_ value: Double) -> String {
    showsPounds ? text.tick(value) : value.formatted(.number.precision(.fractionLength(0...2)))
  }

  private var hasValues: Bool { !points.isEmpty || columns.contains { $0.total > 0 } }
}
