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
      let reading = try WidgetTextLayout.read(
        view.environment(\.locale, Locale(identifier: locale))
          .environment(\.timeZone, .gmt)
          .environment(\.legibilityWeight, weight)
          .dynamicTypeSize(typeSize), size: size, checksGlyphInk: expectsGlyph)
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
        for mark in marks {
          switch mark.kind {
          case .obstacle where Self.touches(line.bounds, mark.bounds):
            failures.append("Text \(line.text) at \(line.bounds) touches glyph at \(mark.bounds)")
          case .container:
            let belongs = line.origin.map { mark.textOrigins.contains($0) } ?? false
            if belongs && !mark.bounds.contains(line.bounds) {
              failures.append("Text \(line.text) at \(line.bounds) leaves container \(mark.bounds)")
            } else if !belongs && Self.touches(line.bounds, mark.bounds) {
              failures.append(
                "Text \(line.text) at \(line.bounds) touches container \(mark.bounds)")
            }
          default: break
          }
        }
      }
      failures += markViolations(in: snapped)
      return failures
    }

    private func markViolations(in content: CGRect) -> [String] {
      var failures: [String] = []
      let shapes = marks.filter { $0.kind == .obstacle || $0.kind == .container }
      for mark in marks where mark.kind != .text {
        if mark.bounds.isEmpty || !content.contains(mark.bounds) {
          failures.append("\(mark.kind) at \(mark.bounds) invalid in \(content)")
        }
      }
      for (index, mark) in shapes.enumerated() {
        for other in shapes.dropFirst(index + 1) {
          // A tile's own glyph is inside its background, not a collision.
          if mark.kind != other.kind && mark.container != nil && mark.container == other.container {
            let container = mark.kind == .container ? mark : other
            let glyph = mark.kind == .obstacle ? mark : other
            if !container.bounds.contains(glyph.bounds) {
              failures.append("Glyph at \(glyph.bounds) leaves container \(container.bounds)")
            }
            continue
          }
          if Self.touches(mark.bounds, other.bounds, apart: 2) {
            failures.append(
              "\(mark.kind) at \(mark.bounds) touches \(other.kind) at \(other.bounds)")
          }
        }
      }
      return failures
    }

    /// Side by side at least 2 pt apart; text ink half a point less, because it is measured in half points.
    private static func touches(_ first: CGRect, _ second: CGRect, apart: CGFloat = 1.5) -> Bool {
      let xGap = max(first.minX, second.minX) - min(first.maxX, second.maxX)
      let yGap = max(first.minY, second.minY) - min(first.maxY, second.maxY)
      return (yGap < 0 && xGap < apart) || (xGap <= 0 && yGap == 0)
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
    _ face: some View, size: CGSize, checksGlyphInk: Bool = false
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
        addPlot(result, origin: mark.bounds.origin, to: &reading)
      }
    #endif
    return reading
  }

  #if DEBUG
    private static func addPlot(
      _ result: WidgetPlotReading, origin: CGPoint, to reading: inout Reading
    ) {
      guard let now = result.now else {
        reading.plotFailures.append("Missing now label")
        return
      }
      if result.hours.isEmpty {
        reading.plotFailures.append("Missing hour labels")
      }
      let frames = ([now] + result.hours).sorted { $0.minX < $1.minX }
      for (index, frame) in frames.enumerated() {
        if frame.isEmpty || !result.band.contains(frame) {
          reading.plotFailures.append("Day-line label \(frame) leaves band \(result.band)")
        }
        if index > 0 && frame.minX - frames[index - 1].maxX < 4 - 0.000_001 {
          reading.plotFailures.append("Day-line labels have less than 4 pt clearance")
        }
        reading.plot.append(
          Line(text: -index - 1, bounds: frame.offsetBy(dx: origin.x, dy: origin.y)))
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

@MainActor
struct WidgetTextLayoutTests {
  @Test func boldTextWidensInk() throws {
    let size = CGSize(width: 300, height: 48)
    let text = Text("Bold Text changes width").font(.body)
    let regular = try WidgetTextLayout.read(
      text.environment(\.legibilityWeight, .regular), size: size)
    let bold = try WidgetTextLayout.read(text.environment(\.legibilityWeight, .bold), size: size)
    let regularWidth = try #require(regular.lines.first).bounds.width
    let boldWidth = try #require(bold.lines.first).bounds.width
    #expect(boldWidth > regularWidth)
  }

  @Test func resolvesTextOriginsBeforeCheckingInk() throws {
    let size = CGSize(width: 160, height: 48)
    let text = Text("MMMM").font(.system(size: 14))
    for (offset, overlaps) in [(0.0, true), (70, false)] {
      let face = ZStack(alignment: .leading) {
        text
        text.padding(.leading, offset)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      let reading = try WidgetTextLayout.read(face, size: size)
      #expect(reading.lines.count == 2)
      let violations = reading.violations(in: size, minimumTexts: 2)
      #expect(violations.isEmpty == !overlaps, "\(violations)")
    }
  }

  @Test func detectsTruncationAndMissingText() throws {
    let size = CGSize(width: 50, height: 48)
    let fit = try WidgetTextLayout.read(Text("Short"), size: size)
    #expect(fit.violations(in: size, minimumTexts: 1).isEmpty)
    #expect(!fit.violations(in: size, minimumTexts: 2).isEmpty)
    let cut = try WidgetTextLayout.read(
      Text("This text must be truncated").lineLimit(1), size: size)
    #expect(!cut.truncated.isEmpty)
  }

  @Test func detectsTouchingAndOverflow() {
    let size = CGSize(width: 50, height: 48)
    let left = WidgetTextLayout.Line(text: 0, bounds: CGRect(x: 10, y: 10, width: 20, height: 10))
    for (offset, fails) in [(29.0, true), (30, true), (31, true), (32, false), (43, true)] {
      let right = WidgetTextLayout.Line(
        text: 1, bounds: CGRect(x: offset, y: 10, width: 8, height: 10))
      let reading = WidgetTextLayout.Reading(lines: [left, right], truncated: [])
      #expect(reading.violations(in: size, minimumTexts: 2).isEmpty == !fails, "x = \(offset)")
    }
    let below = WidgetTextLayout.Line(text: 1, bounds: CGRect(x: 10, y: 20, width: 8, height: 10))
    let reading = WidgetTextLayout.Reading(lines: [left, below], truncated: [])
    #expect(!reading.violations(in: size, minimumTexts: 2).isEmpty)
  }

  @Test func detectsCrossingAMarkedContainer() throws {
    #if DEBUG
      let size = CGSize(width: 100, height: 48)
      for leading in [0.0, 28.0] {
        let face = Text("Full value").fixedSize().padding(.leading, leading)
          .frame(width: 24, height: 25, alignment: .leading).clipped().widgetLayoutMark(.container)
        let reading = try WidgetTextLayout.read(
          face.frame(maxWidth: .infinity, alignment: .leading), size: size)
        #expect(reading.marks.count == 1)
        #expect(
          reading.violations(in: size, minimumTexts: 1).contains { $0.contains("leaves container") }
        )
      }
    #endif
  }

  @Test func detectsMissingTouchingAndOverflowingGlyphs() throws {
    #if DEBUG
      let size = CGSize(width: 48, height: 24)
      let glyph = Circle().frame(width: 20, height: 20).widgetLayoutMark(.obstacle)
      let present = try WidgetTextLayout.read(glyph, size: size, checksGlyphInk: true)
      #expect(present.violations(in: size, minimumTexts: 0, expectsGlyph: true).isEmpty)
      let blank = Color.clear.frame(width: 20, height: 20).widgetLayoutMark(.obstacle)
      let missing = try WidgetTextLayout.read(blank, size: size, checksGlyphInk: true)
      #expect(
        missing.violations(in: size, minimumTexts: 0, expectsGlyph: true).contains(
          "Missing glyph ink"))
      let overlap = try WidgetTextLayout.read(
        HStack(spacing: 0) {
          glyph
          glyph
          glyph
        }, size: size)
      let violations = overlap.violations(in: size, minimumTexts: 0)
      #expect(violations.contains { $0.contains("invalid in") })
      #expect(violations.contains { $0.contains("touches") })
    #endif
  }
}
