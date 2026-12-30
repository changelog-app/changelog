import Core
import SwiftUI
import WidgetKit

private typealias LineStyle = Pebble.WidgetDayLine

struct CareGlyph: View {
  private final class Assets {}
  static let assetBundle = Bundle(for: Assets.self)
  let name: String
  let size: CGFloat
  @Environment(\.widgetRenderingMode) private var mode

  static func nursing(_ side: Side?) -> String {
    switch side {
    case .both: "circle.fill"
    case .right: "glyph-nurseR"
    default: "glyph-nurse"
    }
  }

  var body: some View {
    let image =
      name == "circle.fill"
      ? Image(systemName: name) : Image(decorative: name, bundle: Self.assetBundle)
    image.renderingMode(.template).resizable()
      .widgetAccentedRenderingMode(mode == .accented ? .accentedDesaturated : nil)
      .scaledToFit().frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

struct CareChip: View {
  let glyph: String
  let size: CGFloat
  let palette: PebblePalette
  var running = false
  var ratio = 0.56
  var count = 1
  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let fill =
      mode == .accented
      ? Color.primary.opacity(0.16) : (running ? palette.stopFill : palette.chipFill)
    ZStack {
      if count > 1 {
        Circle().fill(fill).offset(x: size * 0.18)
      }
      Circle().fill(fill)
      if contrast == .increased {
        Circle().strokeBorder(
          palette.clay ? palette.estimateOutline(for: contrast) : palette.estimateOutline,
          lineWidth: 1)
      }
      if count > 1 {
        Text("\(count)")
          .font(.system(size: size * LineStyle.clusterCountRatio, weight: .heavy, design: .rounded))
          .monospacedDigit().minimumScaleFactor(0.7)
          .widgetLayoutMark(.text, "cluster count")
      } else {
        CareGlyph(name: glyph, size: size * ratio)
      }
    }
    .foregroundStyle(running ? palette.stopLabel : palette.chipGlyph)
    .frame(width: size, height: size)
  }
}

struct CareDayLine: View {
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  let marks: [WidgetSnapshot.Mark]
  let running: Date?
  let side: Side?
  let estimate: EstimateMarker?
  let timesOnly: Bool
  let axisOnly: Bool
  let summary: String

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.calendar) private var calendar
  @Environment(\.redactionReasons) private var redaction
  @Environment(\.locale) private var locale
  #if DEBUG
    @Environment(\.recordWidgetPlot) private var recordPlot
  #endif

  private var large: Bool { family == .systemLarge }
  private var line: LineStyle {
    family == .systemSmall ? .small : large ? .large : .medium
  }
  private var lanes: CGFloat { line.height - line.labelHeight }
  private var feed: CGFloat { line.feedChip }
  private var surface: Color { palette.surfaceRaised }
  private var window: DayLineWindow { DayLineWindow(now: now) }
  private var hidden: Bool { CareWidgetPrivacy.redacts(family) && redaction.contains(.privacy) }
  private var showsDetails: Bool { CareWidgetPrivacy.redacts(family) && !timesOnly }

  var body: some View {
    if axisOnly || hidden || !showsDetails {
      drawing.accessibilityHidden(true)
    } else {
      drawing
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("widgetDayLine")
        .accessibilityLabel("Last 12 hours")
        .accessibilityValue(speech)
    }
  }

  static let aroundNowSpeech = "Next feed estimate: around now."

  /// Small shows the ring without words. Larger faces speak the estimate with their foot.
  var speech: String {
    guard family == .systemSmall, estimate == .now else { return summary }
    return summary.isEmpty ? Self.aroundNowSpeech : "\(summary) \(Self.aroundNowSpeech)"
  }

  private var drawing: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let current = width * window.fraction(for: now)
      ZStack(alignment: .topLeading) {
        axis(current: current)
        if line.labelHeight > 0 { labels }
        if !hidden && !axisOnly {
          Group {
            // Below the chips, so it never covers an entry close to now.
            if estimate == .now, showsDetails { aroundNow.position(x: current, y: lanes / 2) }
            lane(above: true, width: width)
            lane(above: false, width: width)
            if let running, running <= now {
              session(start: running, width: width, current: current)
                .widgetAccentable()
            } else if case .time(let estimate) = estimate, showsDetails {
              marker(at: width * window.fraction(for: estimate))
            }
            let radius = max(LineStyle.nowDotMin, feed * LineStyle.nowDotRatio)
            Circle().fill(running == nil ? palette.textPrimary : palette.runBar)
              .frame(width: radius * 2, height: radius * 2)
              .widgetLayoutMark(.mark, "now")
              .background(ring)
              .widgetAccentable(running != nil)
              .position(x: current, y: lanes / 2)
          }
          .carePrivacy(family)
        }
      }
    }
    .padding(.horizontal, feed / 2 + 1)
    .frame(height: line.height)
  }

  private var hours: [Date] {
    guard let first = calendar.dateInterval(of: .hour, for: window.start)?.end else { return [] }
    return stride(from: first, through: window.end, by: 3600).map { $0 }
  }

  private func axis(current: CGFloat) -> some View {
    Canvas { context, size in
      let middle = size.height / 2
      let high = contrast == .increased
      let ink = palette.clay ? palette.textSecondary : palette.textSecondary.opacity(0.6)
      var past = Path()
      past.move(to: CGPoint(x: 0, y: middle))
      past.addLine(to: CGPoint(x: current, y: middle))
      context.stroke(
        past, with: .color(high ? ink : palette.separator),
        style: StrokeStyle(lineWidth: LineStyle.pastWidth, lineCap: .round))
      var future = Path()
      future.move(to: CGPoint(x: current, y: middle))
      future.addLine(to: CGPoint(x: size.width, y: middle))
      context.stroke(
        future, with: .color(high ? palette.textSecondary : palette.dayLineEstimate),
        style: StrokeStyle(lineWidth: LineStyle.futureWidth, dash: LineStyle.futureDash))
      for date in hours {
        let tick = CGRect(
          x: size.width * window.fraction(for: date) - LineStyle.tickWidth / 2,
          y: middle - LineStyle.tickHeight / 2,
          width: LineStyle.tickWidth, height: LineStyle.tickHeight)
        let opacity = date > now ? LineStyle.tickOpacityFuture : LineStyle.tickOpacityPast
        context.fill(Path(tick), with: .color(palette.textSecondary.opacity(opacity)))
      }
    }.frame(height: lanes)
      .background {
        Color.clear.frame(height: LineStyle.tickHeight).widgetLayoutMark(.mark, "axis")
      }
  }

  private var labels: some View {
    Canvas { context, size in
      let baseline = lanes + line.labelHeight / 2
      let limit = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
      var current = context.resolve(Text("now").font(.caption2.bold()))
      current.shading = .color(palette.textPrimary)
      let hourLabels = hours.compactMap { date -> (GraphicsContext.ResolvedText, Date)? in
        guard calendar.component(.hour, from: date).isMultiple(of: LineStyle.labelEveryHours),
          abs(date.timeIntervalSince(now)) >= LineStyle.labelNowClearance
        else { return nil }
        var hour = context.resolve(
          Text(date, format: .dateTime.locale(locale).hour()).font(.caption2.weight(.medium)))
        hour.shading = .color(palette.textSecondary)
        return (hour, date)
      }
      let hourWidths = hourLabels.map { $0.0.measure(in: limit).width }
      let labels = DayLineWindow.plotLabels(
        nowCenter: size.width * window.fraction(for: now),
        nowWidth: current.measure(in: limit).width,
        hours: hourLabels.enumerated().map { index, label in
          (size.width * window.fraction(for: label.1), hourWidths[index])
        },
        plotWidth: size.width)
      if let frame = labels.now {
        context.draw(
          current, at: CGPoint(x: (frame.lowerBound + frame.upperBound) / 2, y: baseline))
      }
      for (index, label) in hourLabels.enumerated() {
        guard let frame = labels.hours[index] else { continue }
        context.draw(
          label.0, at: CGPoint(x: (frame.lowerBound + frame.upperBound) / 2, y: baseline))
      }
      #if DEBUG
        if let recordPlot {
          recordPlot(
            .init(
              band: CGRect(x: 0, y: lanes, width: size.width, height: line.labelHeight),
              now: labels.now, hours: Array(labels.hours.values)))
        }
      #endif
    }
    .frame(height: line.height)
    .widgetLayoutMark(.plot)
  }
}

extension CareDayLine {
  private var ring: some View {
    Circle().fill(mode == .accented ? Color.clear : surface).padding(-LineStyle.chipRing)
  }

  private func lane(above: Bool, width: CGFloat) -> some View {
    let size = above ? feed : line.diaperChip
    let offset = (size / 2 + line.lift) * (above ? -1 : 1)
    let split = DayLineWindow.lanes(marks)
    let events = above ? split.feeds : split.diapers
    let clusters = window.clusters(events, width: width, chip: size)
    return ForEach(clusters.indices, id: \.self) { index in
      let cluster = clusters[index]
      let pos = width * cluster.fraction
      let nursing = CareGlyph.nursing(cluster.mark.side)
      let glyph = above ? (cluster.mark.kind == .bottle ? "glyph-bottle" : nursing) : "glyph-diaper"
      Rectangle().fill(palette.separator).frame(width: LineStyle.stemWidth, height: abs(offset))
        .widgetLayoutMark(.detail, above ? "feed stem" : "diaper stem")
        .position(x: pos, y: lanes / 2 + offset / 2)
      Group {
        if !showsDetails {
          Circle().fill(above ? palette.logButtonGlyph : palette.textSecondary)
            .frame(width: 6, height: 6)
        } else if line.silhouette && cluster.count == 1 {
          CareGlyph(name: glyph == "circle.fill" ? glyph : glyph + "-fill", size: size)
            .foregroundStyle(above ? palette.logButtonGlyph : palette.textSecondary)
        } else {
          CareChip(
            glyph: glyph, size: size, palette: palette, ratio: LineStyle.chipGlyphRatio,
            count: cluster.count
          )
          .background(ring)
        }
      }
      .widgetLayoutMark(.mark, above ? "feed entry" : "diaper entry")
      .widgetAccentable(above)
      .position(x: pos, y: lanes / 2 + offset)
    }
  }

  @ViewBuilder private func session(start: Date, width: CGFloat, current: CGFloat) -> some View {
    let pos = max(0, width * window.fraction(for: start))
    let offset = feed / 2 + line.lift
    let thickness = max(LineStyle.runBarMin, feed * LineStyle.runBarRatio)
    Capsule().fill(palette.runBar)
      .frame(width: current - pos + thickness, height: thickness)
      .widgetLayoutMark(.mark, "session")
      .position(x: (current + pos) / 2, y: lanes / 2)
    if start >= window.start {
      Rectangle().fill(palette.runBar).frame(width: LineStyle.stemWidth, height: offset)
        .widgetLayoutMark(.detail, "session stem")
        .position(x: pos, y: lanes / 2 - offset / 2)
      Group {
        if !showsDetails {
          Circle().fill(palette.runBar).frame(width: 6, height: 6)
        } else {
          CareChip(
            glyph: CareGlyph.nursing(side), size: feed, palette: palette, running: true,
            ratio: LineStyle.chipGlyphRatio
          )
        }
      }
      .widgetLayoutMark(.mark, "session entry")
      .background(ring)
      .position(x: pos, y: lanes / 2 - offset)
    }
  }

  private var aroundNow: some View {
    Circle().strokeBorder(
      palette.estimateDash(for: contrast),
      style: StrokeStyle(lineWidth: LineStyle.chipRing, dash: LineStyle.estimateDash)
    )
    .frame(width: line.aroundNowRing, height: line.aroundNowRing)
    .widgetLayoutMark(.mark, "around now")
  }

  @ViewBuilder private func marker(at position: CGFloat) -> some View {
    let offset = feed / 2 + line.lift
    let style = StrokeStyle(lineWidth: LineStyle.chipRing, dash: LineStyle.estimateDash)
    let diameter = feed - LineStyle.estimateMarkerInset
    Path { path in
      path.move(to: CGPoint(x: position, y: lanes / 2))
      path.addLine(to: CGPoint(x: position, y: lanes / 2 - offset))
    }.stroke(palette.estimateDash(for: contrast), style: style)
      .widgetLayoutMark(.detail, "estimate stem")
    Circle().fill(mode == .accented ? Color.clear : surface)
      .overlay(Circle().stroke(palette.estimateDash(for: contrast), style: style))
      .frame(width: diameter, height: diameter)
      .widgetLayoutMark(.mark, "estimate")
      .position(x: position, y: lanes / 2 - offset)
  }
}
