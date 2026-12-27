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
      expectsGlyph: Bool = false, expectsPlotLabels: Bool = false, elements: Set<String> = []
    ) throws {
      // At xxLarge a label can end inside the band's last point.
      let scale: CGFloat = expectsPlotLabels && typeSize >= .xxLarge ? 3 : 1
      let reading = try WidgetTextLayout.read(
        view.environment(\.locale, Locale(identifier: locale))
          .environment(\.timeZone, .gmt)
          .environment(\.legibilityWeight, weight)
          .dynamicTypeSize(typeSize), size: size, checksGlyphInk: expectsGlyph,
        scale: scale)
      let violations =
        reading.violations(
          in: size, minimumTexts: minimum, expectsGlyph: expectsGlyph,
          expectsPlotLabels: expectsPlotLabels) + reading.missingElements(elements)
      let evidence = "\(context), \(size), \(locale), \(weight), \(typeSize)"
      #expect(violations.isEmpty, "\(evidence): \(violations.joined(separator: "; "))")
    }
  }
  struct Line {
    let text: Int
    let bounds: CGRect
    var origin: CGPoint?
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
      let hasAxis = marks.contains { $0.kind == .plotObstacle && $0.element == "axis" }
      if expectsPlotLabels && !hasAxis {
        failures.append("Missing day-line axis bounds")
      }
      failures += plotFailures
      failures += truncated.map { "Text \($0) truncated" }
      let allText = lines + plot
      for (index, line) in allText.enumerated() {
        if !(line.text < 0 ? snapped : content).contains(line.bounds) {
          failures.append("Text \(line.text) at \(line.bounds) leaves \(content)")
        }
        for other in allText.dropFirst(index + 1) where line.text != other.text {
          if Self.touches(line.bounds, other.bounds) {
            failures.append(
              "Text \(line.text) at \(line.bounds) touches \(other.text) at \(other.bounds)")
          }
        }
        failures += textMarkViolations(line)
      }
      failures += markViolations(in: snapped)
      return failures
    }

    private func textMarkViolations(_ line: Line) -> [String] {
      func owns(_ mark: Mark) -> Bool {
        line.origin.map { mark.textOrigins.contains($0) } ?? false
      }
      let inPlotChip = marks.contains { $0.kind == .plotObstacle && owns($0) }
      return marks.compactMap { mark in
        let bounds = mark.bounds
        let text = "Text \(line.text) at \(line.bounds)"
        let touches = Self.touches(line.bounds, bounds)
        switch mark.kind {
        case .obstacle where touches:
          return "\(text) touches glyph at \(bounds)"
        case .plotObstacle:
          if owns(mark) && !bounds.contains(line.bounds) {
            return "\(text) leaves day-line \(bounds)"
          }
          if !inPlotChip && touches {
            return "\(text) touches day-line \(mark.element ?? "element") at \(bounds)"
          }
        case .container:
          if owns(mark) {
            return bounds.contains(line.bounds) ? nil : "\(text) leaves container \(bounds)"
          }
          if touches { return "\(text) touches container \(bounds)" }
        default: break
        }
        return nil
      }
    }

    private func markViolations(in content: CGRect) -> [String] {
      var failures: [String] = []
      let shapes = marks.filter {
        $0.kind == .obstacle || $0.kind == .container || $0.kind == .plotObstacle
      }
      for mark in marks where mark.kind != .text {
        if mark.bounds.isEmpty || !content.contains(mark.bounds) {
          failures.append("\(mark.kind) at \(mark.bounds) invalid in \(content)")
        }
      }
      for (index, mark) in shapes.enumerated() {
        for other in shapes.dropFirst(index + 1) {
          // Axis, ticks, stems and data marks intentionally layer within the plot.
          if mark.kind == .plotObstacle && other.kind == .plotObstacle { continue }
          // A tile's own glyph is inside its background, not a collision.
          if mark.kind != other.kind && mark.container != nil && mark.container == other.container {
            let container = mark.kind == .container ? mark : other
            let glyph = mark.kind == .obstacle ? mark : other
            if !container.bounds.contains(glyph.bounds) {
              failures.append("Glyph at \(glyph.bounds) leaves container \(container.bounds)")
            }
            continue
          }
          if Self.touches(mark.bounds, other.bounds) {
            let first = mark.element ?? "\(mark.kind)"
            let second = other.element ?? "\(other.kind)"
            failures.append("\(first) at \(mark.bounds) touches \(second) at \(other.bounds)")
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
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: CGRect
    var textOrigins: [CGPoint] = []
    var container: Namespace.ID?
    var element: String?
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

  #if DEBUG
    private static func addPlot(
      _ result: WidgetPlotReading, origin: CGPoint, image: CGImage, to reading: inout Reading
    ) throws {
      guard let now = result.now, !result.hours.isEmpty else {
        reading.plotFailures.append("Missing now or hour labels")
        return
      }
      let band = result.band.offsetBy(dx: origin.x, dy: origin.y)
      // The first point can hold the edge of a chip above. The last pixel stays free unless a label is cut off.
      let scale = CGFloat(image.width) / (reading.contentSize?.width ?? 1)
      let rows =
        Int((band.minY + 1) * scale)..<min(image.height, Int((band.maxY * scale).rounded(.up)))
      let area = CGRect(x: 0, y: rows.lowerBound, width: image.width, height: rows.count)
      let pixels = try WidgetRaster.rgba(#require(image.cropping(to: area)))
      let frames = ([now] + result.hours).sorted { $0.lowerBound < $1.lowerBound }
      for (index, frame) in frames.enumerated() {
        let left = frame.lowerBound + origin.x
        let right = frame.upperBound + origin.x
        let columns = Int(left * scale)..<min(image.width, Int((right * scale).rounded(.up)))
        let inked = rows.filter { row in
          let start = (row - rows.lowerBound) * image.width
          return columns.contains { pixels[(start + $0) * 4 + 3] > 32 }
        }
        guard let top = inked.first, let bottom = inked.last else {
          reading.plotFailures.append("Day-line label at \(frame) isn't drawn")
          continue
        }
        if bottom == rows.upperBound - 1 {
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
    }
  #endif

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
        element: mark.element)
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
      return Line(text: cell.placement.id, bounds: bounds, origin: origin)
    }
  }
}
