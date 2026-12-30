import SwiftUI
import Synchronization
import Testing

@MainActor
enum WidgetTextLayout {
  @MainActor
  struct Configuration {
    let locale: String
    let weight: LegibilityWeight

    func check(
      _ view: some View, size: CGSize, minimum: Int, typeSize: DynamicTypeSize, context: String,
      expectsGlyph: Bool = false, expectsPlotLabels: Bool = false, elements: Set<String> = [],
      known: String? = nil
    ) throws {
      let reading = try WidgetTextLayout.read(
        view.environment(\.locale, Locale(identifier: locale))
          .environment(\.timeZone, .gmt)
          .environment(\.legibilityWeight, weight)
          .dynamicTypeSize(typeSize), size: size, checksGlyphInk: expectsGlyph,
        scale: expectsPlotLabels && typeSize >= .xxLarge ? 3 : 1)  // There a label ends inside the band's last point.
      let violations =
        reading.violations(
          in: size, minimumTexts: minimum, expectsGlyph: expectsGlyph,
          expectsPlotLabels: expectsPlotLabels) + reading.missingElements(elements)
      let evidence = "\(context), \(size), \(locale), \(weight), \(typeSize)"
      // One listed violation of this case (#671). Anything else fails, and so does this one once it's fixed.
      var rest = violations
      if let index = rest.firstIndex(where: { $0 == known }) { rest.remove(at: index) }
      #expect(rest.isEmpty, "\(evidence): \(rest.joined(separator: "; "))")
      if let known {
        withKnownIssue("#671") { #expect(!violations.contains(known), "\(evidence): \(known)") }
      }
    }
  }
  struct Line {
    let text: Int
    let bounds: CGRect
    var origin: CGPoint?
    var points: CGFloat = 99
  }

  struct Reading {
    let lines: [Line]
    let truncated: [Int]
    var marks: [Mark] = []
    var inkedGlyph = false
    var plot = [Line]()
    var plotFailures = [String]()
    var contentSize: CGSize?

    func violations(
      in size: CGSize, minimumTexts: Int, expectsGlyph: Bool = false,
      expectsPlotLabels: Bool = false
    ) -> [String] {
      let content = CGRect(origin: .zero, size: contentSize ?? size)
      // Renderer anchors and Canvas origins can round to the nearest point.
      let snapped = content.insetBy(dx: -0.5, dy: -0.5)
      let measured = Set(lines.map(\.text)).count
      var failures: [String] = measured >= minimumTexts ? [] : ["Only \(measured) text views"]
      if expectsGlyph && !inkedGlyph { failures.append("Missing glyph ink") }
      if expectsPlotLabels && plot.isEmpty { failures.append("Missing day-line labels") }
      failures += plotFailures
      failures += truncated.map { "\(name($0)) truncated" }
      // The floor for shrinking (decision on #671). A cluster's count has its own fixed size.
      let counts = marks.filter { $0.element == "cluster count" }.flatMap(\.textOrigins)
      failures += lines.filter { line in
        line.points < 9 && !counts.contains { $0 == line.origin }
      }.map { "\(name($0.text)) below 9 pt" }
      let allText = lines + plot
      for (index, line) in allText.enumerated() {
        if !(line.text < 0 ? snapped : content).contains(line.bounds) {
          failures.append("Text \(line.text) at \(line.bounds) leaves \(content)")
        }
        for other in allText.dropFirst(index + 1)
        where Self.touches(line.bounds, other.bounds) {
          failures.append(
            "Text \(line.text) at \(line.bounds) touches \(other.text) at \(other.bounds)")
        }
        for mark in marks where mark.kind.takesRoom {
          // Hour labels are drawn text without an origin. They belong to the day line.
          let belongs = line.origin.map(mark.textOrigins.contains) ?? (mark.kind == .region)
          if belongs && !mark.bounds.contains(line.bounds) {
            failures.append(
              "Text \(line.text) at \(line.bounds) leaves \(mark.kind) \(mark.bounds)")
          } else if !belongs && Self.touches(line.bounds, mark.bounds) {
            failures.append(
              "Text \(line.text) at \(line.bounds) touches \(mark.kind) \(mark.bounds)")
          }
        }
      }
      failures += markViolations(in: snapped)
      return failures
    }

    private func name(_ text: Int) -> String {
      let origin = lines.first { $0.text == text }?.origin
      let mark = marks.first { $0.kind == .text && origin.map($0.textOrigins.contains) == true }
      return mark?.element ?? "Text \(text)"
    }

    private func markViolations(in content: CGRect) -> [String] {
      var failures: [String] = []
      let shapes = marks.filter(\.kind.takesRoom)
      for mark in marks where mark.kind != .text {
        if mark.bounds.isEmpty || !content.contains(mark.bounds) {
          failures.append("\(mark.kind) at \(mark.bounds) invalid in \(content)")
        }
      }
      for (index, mark) in shapes.enumerated() {
        for other in shapes.dropFirst(index + 1) {
          if mark.kind == .mark && other.kind == .mark {
            if mark.collides(with: other) {
              failures.append("\(mark.element ?? "mark") collides with \(other.element ?? "mark")")
            }
            continue
          }
          let pair =
            mark.isInside(other) ? (mark, other) : other.isInside(mark) ? (other, mark) : nil
          if let (inner, outer) = pair {
            // Chips stand a little above the line's frame by design.
            let contained = outer.bounds.insetBy(dx: -0.5, dy: -0.5).contains(inner.bounds)
            if inner.kind != .mark, !contained {
              failures.append(
                "\(inner.kind) at \(inner.bounds) leaves \(outer.kind) \(outer.bounds)")
            }
          } else if Self.touches(mark.bounds, other.bounds) {
            failures.append(
              "\(mark.kind) at \(mark.bounds) touches \(other.kind) at \(other.bounds)")
          }
        }
      }
      return failures
    }

    /// Side by side at least 2 pt apart.
    private static func touches(_ first: CGRect, _ second: CGRect) -> Bool {
      let xGap = max(first.minX, second.minX) - min(first.maxX, second.maxX)
      let yGap = max(first.minY, second.minY) - min(first.maxY, second.maxY)
      return (yGap < 0 && xGap < 2) || (xGap <= 0 && yGap == 0)
    }
  }
  private final class Probe {
    var contentSize: CGSize?
    var layouts: [PlacedLine]?
    var truncated: [Int] = []
    var marks: [Mark] = []
  }

  private struct PlacedLine {
    let id: Int
    let line: Text.Layout.Line
    let origin: CGPoint
  }

  private struct Cell {
    let placement: PlacedLine
    let bounds: CGRect
    let top: Int
    let height: Int
  }

  static func read(
    _ face: some View, size: CGSize, checksGlyphInk: Bool = false, scale: CGFloat = 1
  ) throws -> Reading {
    let probe = Probe()
    #if DEBUG
      let plot = Mutex<WidgetPlotReading?>(nil)
      let face = face.environment(\.recordsWidgetLayout, true)
        .environment(\.recordWidgetPlot, { reading in plot.withLock { $0 = reading } })
    #endif
    let renderer = ImageRenderer(
      content: face.frame(width: size.width, height: size.height)
        .background(checksGlyphInk ? Color(red: 1, green: 0, blue: 1) : .clear)
        .overlayPreferenceValue(Text.LayoutKey.self) { texts in
          GeometryReader { geometry in
            record(probe, texts: texts, geometry: geometry)
          }
        }
        .overlayPreferenceValue(WidgetLayoutMarkKey.self) { marks in
          GeometryReader { geometry in
            record(probe, marks: marks, geometry: geometry)
          }
        })
    renderer.scale = scale
    let image = try #require(renderer.cgImage)
    let layouts = try #require(probe.layouts)
    var reading = Reading(
      lines: try inkBounds(layouts), truncated: probe.truncated, marks: probe.marks,
      contentSize: probe.contentSize)
    for axis in probe.marks where axis.element == "axis" {
      guard try !isSolid(image, at: axis.bounds, scale: scale) else { continue }
      reading.plotFailures.append("Day-line axis isn't drawn")
    }
    if checksGlyphInk && probe.marks.contains(where: { $0.kind == .obstacle }) {
      let pixels = try WidgetRaster.rgba(image)
      reading.inkedGlyph = stride(from: 0, to: pixels.count, by: 4).contains { offset in
        pixels[offset + 3] > 32
          && (pixels[offset] < 220 || pixels[offset + 1] > 32 || pixels[offset + 2] < 220)
      }
    }
    #if DEBUG
      let result = plot.withLock { $0 }
      if let result, let mark = probe.marks.first(where: { $0.kind == .plot }) {
        try addPlot(result, origin: mark.bounds.origin, image: image, to: &reading)
      }
    #endif
    return reading
  }

  /// The axis starts with a solid line, so every column there has ink. A tick or a chip alone has not.
  private static func isSolid(_ image: CGImage, at axis: CGRect, scale: CGFloat) throws -> Bool {
    let start = CGRect(x: axis.minX, y: axis.midY - 1, width: 8, height: 2)
    let area = start.applying(.init(scaleX: scale, y: scale)).integral
    let pixels = try WidgetRaster.rgba(#require(image.cropping(to: area)))
    let columns = Int(area.width)
    return (0..<columns).allSatisfy { column in
      stride(from: column * 4 + 3, to: pixels.count, by: columns * 4).contains { pixels[$0] > 0 }
    }
  }

  #if DEBUG
    private static func addPlot(
      _ result: WidgetPlotReading, origin: CGPoint, image: CGImage, to reading: inout Reading
    ) throws {
      guard let now = result.now, !result.hours.isEmpty else {
        reading.plotFailures.append("Missing now or hour labels")
        return
      }
      let band = result.band.offsetBy(dx: origin.x, dy: origin.y)
      // The last pixel stays free unless a label is cut off.
      let scale = CGFloat(image.width) / (reading.contentSize?.width ?? 1)
      let rows =
        Int((band.minY - 2) * scale)..<min(image.height, Int((band.maxY * scale).rounded(.up)))
      let area = CGRect(x: 0, y: rows.lowerBound, width: image.width, height: rows.count)
      let pixels = try WidgetRaster.rgba(#require(image.cropping(to: area)))
      let frames = ([now] + result.hours).sorted { $0.lowerBound < $1.lowerBound }
      for (index, frame) in frames.enumerated() {
        let left = frame.lowerBound + origin.x
        let right = frame.upperBound + origin.x
        let columns = Int(left * scale)..<min(image.width, Int((right * scale).rounded(.up)))
        // The band's first point can hold the edge of a chip just above this label. Without one, ink above the band
        // is a label drawn too high.
        let chip = reading.marks.contains {
          $0.kind == .mark && $0.bounds.maxY > band.minY - 5
            && $0.bounds.minX < right + 3 && $0.bounds.maxX > left - 3
        }
        let inked = rows.filter { row in
          guard !chip || row >= Int((band.minY + 1) * scale) else { return false }
          let start = (row - rows.lowerBound) * image.width
          return columns.contains { pixels[(start + $0) * 4 + 3] > 32 }
        }
        guard let top = inked.first, let bottom = inked.last else {
          reading.plotFailures.append("Day-line label at \(frame) isn't drawn")
          continue
        }
        if bottom == rows.upperBound - 1 || top < Int(band.minY * scale) {
          reading.plotFailures.append(
            "Day-line label at \(frame) fills rows \(top)-\(bottom) of \(rows)")
        }
        if index > 0 && frame.lowerBound - frames[index - 1].upperBound < 4 - 0.000_001 {
          reading.plotFailures.append("Day-line labels have less than 4 pt clearance")
        }
        reading.plot.append(
          Line(
            text: -index - 1,
            bounds: CGRect(
              x: left, y: CGFloat(top) / scale, width: right - left,
              height: CGFloat(bottom - top + 1) / scale)))
      }
      // They stand on one line, so a chip can't hide a single label drawn too high.
      let feet = reading.plot.map(\.bounds.maxY)
      if let low = feet.min(), let high = feet.max(), high - low > 1 {
        reading.plotFailures.append("Day-line labels stand on different lines: \(feet)")
      }
    }
  #endif

}

extension WidgetTextLayout {
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: CGRect
    var textOrigins: [CGPoint] = []
    var container: Namespace.ID?
    var parent: Namespace.ID?
    var element: String?

    /// For the day line. The running bar and now lie on the axis. A running entry never clusters, so it can cover half
    /// of the feed before it. Neighbors in a lane may share a tenth (all widgets §4).
    func collides(with other: Mark) -> Bool {
      let pair = Set([element, other.element].compactMap(\.self))
      // The ring around now is drawn below every chip.
      if pair.contains("around now") { return false }
      if pair.count == 2 && pair.isSubset(of: ["axis", "session", "now"]) { return false }
      let shared = bounds.intersection(other.bounds)
      let share = pair.count == 1 ? 0.1 : pair == ["feed entry", "session entry"] ? 0.5 : 0
      let allowed = min(bounds.width, other.bounds.width) * share + 0.5
      // At its lowest the Lock Screen line lets a running entry dip 0.5 pt into now. Views also land on whole points.
      return !shared.isNull && shared.height > 1.5 && shared.width > allowed
    }

    func isInside(_ other: Mark) -> Bool { parent != nil && parent == other.container }
  }
}

extension WidgetTextLayout {
  private static func record(
    _ probe: Probe, texts: Text.LayoutKey.Value, geometry: GeometryProxy
  ) -> some View {
    var lines: [PlacedLine] = []
    var truncated: [Int] = []
    for (index, text) in texts.enumerated() {
      let origin = geometry[text.origin]
      if text.layout.isTruncated { truncated.append(index) }
      for line in text.layout where !line.typographicBounds.rect.isEmpty {
        lines.append(PlacedLine(id: index, line: line, origin: origin))
      }
    }
    probe.layouts = lines
    probe.contentSize = geometry.size
    probe.truncated = truncated
    return Color.clear
  }

  private static func record(
    _ probe: Probe, marks: [WidgetLayoutMarkKey.Mark], geometry: GeometryProxy
  ) -> some View {
    probe.marks = marks.map { mark in
      Mark(
        kind: mark.kind, bounds: geometry[mark.bounds],
        textOrigins: mark.textOrigins.map { geometry[$0] }, container: mark.container,
        parent: mark.parent, element: mark.element)
    }
    return Color.clear
  }

  private static func inkBounds(_ lines: [PlacedLine]) throws -> [Line] {
    guard !lines.isEmpty else { return [] }
    // Draw each actual line in its own cell. A neighboring glyph cannot hide overdraw.
    var height = 0
    let cells = lines.map { placement in
      let bounds = placement.line.typographicBounds.rect.integral.insetBy(dx: -4, dy: -4)
      let cell = Cell(placement: placement, bounds: bounds, top: height, height: Int(bounds.height))
      height += cell.height
      return cell
    }
    let width = cells.map(\.bounds.width).max() ?? 1
    let atlas = Canvas { context, _ in
      for cell in cells {
        var local = context
        local.translateBy(x: -cell.bounds.minX, y: CGFloat(cell.top) - cell.bounds.minY)
        local.draw(cell.placement.line)
      }
    }
    .frame(width: width, height: CGFloat(height))
    let renderer = ImageRenderer(content: atlas)
    let scale = 2
    renderer.scale = CGFloat(scale)
    let image = try #require(renderer.cgImage)
    try #require(image.width == Int(width) * scale && image.height == height * scale)
    let pixels = try WidgetRaster.rgba(image)
    return cells.compactMap { cell in
      let ink = WidgetRaster.ink(
        pixels, stride: image.width, top: cell.top * scale,
        width: Int(cell.bounds.width) * scale, height: cell.height * scale)
      guard let ink else { return nil }
      let origin = cell.placement.origin
      let bounds = ink.applying(CGAffineTransform(scaleX: 0.5, y: 0.5))
        .offsetBy(dx: cell.bounds.minX + origin.x, dy: cell.bounds.minY + origin.y)
      // SF's ascent and descent are 1.193 of its size, so a line tells the size it was drawn at.
      let type = cell.placement.line.typographicBounds
      return Line(
        text: cell.placement.id, bounds: bounds, origin: origin,
        points: ((type.ascent + type.descent) / 1.193 * 10).rounded() / 10)
    }
  }
}
