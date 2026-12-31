import Core
import SwiftUI

/// The growth chart across the whole screen. `GrowthChartLayout` decides where everything stands.
struct GrowthChart: View {
  let plan: GrowthChartPlan
  let selected: Int?
  let select: (Int) -> Void

  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.Trends
  private var layout: GrowthChartLayout { plan.layout }
  private var data: GrowthChartData { plan.data }
  private var fonts: GrowthChartFonts { plan.fonts }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let selected {
        outline(selected).fill(palette.chipFill)
      }
      WeightBandShade(edges: layout.shade)
      grid
      lines(layout.curves + leaders).stroke(palette.textSecondary, lineWidth: Size.curveWidth)
      if let selected {
        outline(selected).stroke(palette.chipGlyph, lineWidth: Size.outline).mask { gaps }
      }
      lines([layout.points]).stroke(
        palette.runBar, style: StrokeStyle(lineWidth: Size.lineWidth, lineJoin: .round))
      ForEach(Array(layout.points.enumerated()), id: \.offset) { _, point in
        Circle().fill(palette.background)
          .strokeBorder(palette.runBar, lineWidth: Size.lineWidth)
          .frame(width: Size.dot, height: Size.dot)
          .position(point)
      }
      scale
      ranks
      reading
      dates.offset(y: layout.height)
    }
    .frame(width: layout.width, height: plan.height, alignment: .topLeading)
    .contentShape(Rectangle())
    .gesture(
      SpatialTapGesture().onEnded { tap in
        select(layout.day(at: tap.location.x, nearReadings: data.period.span == .allTime))
      })
  }

  private var grid: some View {
    ZStack(alignment: .topLeading) {
      ForEach([0, layout.height / 2], id: \.self) { height in
        palette.separator.frame(height: 1).offset(y: height - 0.5)
      }
      palette.textSecondary.frame(height: 1).offset(y: layout.height - 0.5)
    }
  }

  private func lines(_ lines: [[CGPoint]]) -> Path {
    Path { path in
      for line in lines { path.addLines(line) }
    }
  }

  private func outline(_ day: Int) -> Path {
    Path(
      roundedRect: layout.outline(day), cornerRadius: Size.selectionRadius, style: .continuous)
  }

  /// The outline leaves the words free.
  private var gaps: some View {
    Path { path in
      path.addRect(CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
      for frame in layout.scaleLabels + [layout.reading, layout.credit].compactMap(\.self) {
        path.addRect(frame.insetBy(dx: -3, dy: -1))
      }
    }
    .fill(style: FillStyle(eoFill: true))
  }

  private func text(_ words: String, _ font: UIFont, in frame: CGRect) -> some View {
    Text(words).font(Font(font))
      .lineLimit(1)
      .fixedSize()
      .frame(width: frame.width, height: frame.height, alignment: .leading)
      .offset(x: frame.minX, y: frame.minY)
  }

  private var scale: some View {
    let scale = layout.scale
    return ForEach(
      Array(zip([scale.top, scale.middle, scale.bottom], layout.scaleLabels).enumerated()),
      id: \.offset
    ) { _, line in
      text(data.scaleLabel(line.0), fonts.label, in: line.1)
        .foregroundStyle(palette.textSecondary)
    }
  }

  private var leaders: [[CGPoint]] {
    layout.ranks(selected: selected).compactMap(\.self).compactMap(\.leader).map {
      [$0.start, $0.end]
    }
  }

  private var ranks: some View {
    ForEach(Array(layout.ranks(selected: selected).enumerated()), id: \.offset) { line, rank in
      if let rank {
        text(GrowthChartData.ranks[line], fonts.label, in: rank.frame)
          .foregroundStyle(palette.textSecondary)
      }
    }
  }

  /// Empty on a day without this field: never another day's value.
  @ViewBuilder private var reading: some View {
    if let shown = selected.map({ data.readings[$0] }) ?? data.latest {
      VStack(alignment: .leading, spacing: 0) {
        Text(shown.value).font(Font(fonts.value)).foregroundStyle(palette.textPrimary)
        ForEach(shown.details, id: \.self) {
          Text($0).font(Font(fonts.detail)).foregroundStyle(palette.textSecondary)
        }
      }
      .lineLimit(1)
      .fixedSize()
      .frame(
        width: layout.reading.width, height: layout.reading.height, alignment: .topLeading
      )
      .offset(x: layout.reading.minX, y: layout.reading.minY)
    }
  }

  private var dates: some View {
    ZStack(alignment: .topLeading) {
      ForEach(plan.dates, id: \.frame.minX) { label in
        text(label.text, fonts.date, in: label.frame.offsetBy(dx: 0, dy: GrowthChartPlan.dateGap))
          .foregroundStyle(palette.textSecondary)
      }
    }
  }
}

/// One chart, ready to draw. Going through the days leaves it as it is.
struct GrowthChartPlan {
  struct Key: Equatable {
    let log: Int
    let period: TrendsPeriod
    let today: Date
    let field: TrendsGrowthField
    let units: GrowthUnits
    let locale: Locale
    let size: CGSize
    let typeSize: DynamicTypeSize
    let bold: Bool
    let band: WeightBand?
  }

  static let dateGap: CGFloat = 6

  let data: GrowthChartData
  let layout: GrowthChartLayout
  let fonts: GrowthChartFonts
  let dates: [GrowthChartData.DateLabel]

  /// The chart with its dates.
  var height: CGFloat { layout.height + Self.datesHeight(fonts) }

  static func datesHeight(_ fonts: GrowthChartFonts) -> CGFloat {
    fonts.date.lineHeight.rounded(.up) + 2 * dateGap
  }

  /// `size` is that of the plot, without the dates.
  init(trends: Trends, key: Key, text: TrendsText) {
    let size = key.size
    data = GrowthChartData(
      trends: trends, period: key.period, field: key.field, text: text,
      margin: GrowthChartData.margin(width: size.width, days: key.period.days.count),
      now: key.today, band: key.band)
    fonts = GrowthChartFonts(
      key.typeSize, bold: key.bold, compact: size.height < GrowthChartLayout.compactHeight
    ).fitting(data.readings.values, in: size.width)
    layout = GrowthChartLayout(
      data.input(
        width: size.width, height: size.height, fonts: fonts,
        grows: key.typeSize.isAccessibilitySize))
    dates = data.dates(now: key.today, layout: layout, fonts: fonts)
  }
}

@MainActor
final class GrowthChartCache {
  private var key: GrowthChartPlan.Key?
  private var plan: GrowthChartPlan?

  func plan(_ key: GrowthChartPlan.Key, make: () -> GrowthChartPlan) -> GrowthChartPlan {
    if let plan, self.key == key { return plan }
    let plan = make()
    self.key = key
    self.plan = plan
    return plan
  }
}
