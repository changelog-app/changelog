import SwiftUI
import Testing

@MainActor
enum WidgetTextLayout {
  @MainActor
  struct Configuration {
    let locale: String
    let weight: LegibilityWeight

    func check(
      _ view: some View, size: CGSize, minimum: Int, typeSize: DynamicTypeSize, context: String
    ) throws {
      let reading = try WidgetTextLayout.read(
        view.environment(\.locale, Locale(identifier: locale))
          .environment(\.timeZone, .gmt)
          .environment(\.legibilityWeight, weight)
          .dynamicTypeSize(typeSize), size: size)
      let violations = reading.violations(in: size, minimumTexts: minimum)
      let evidence = "\(context), \(size), \(locale), \(weight), \(typeSize)"
      #expect(violations.isEmpty, "\(evidence): \(violations.joined(separator: "; "))")
    }
  }

  struct Line {
    let text: Int
    let bounds: CGRect
  }

  struct Reading {
    let lines: [Line]
    let truncated: [Int]
    var marks: [Mark] = []

    func violations(in size: CGSize, minimumTexts: Int) -> [String] {
      let content = CGRect(origin: .zero, size: size)
      let measured = Set(lines.map(\.text)).count
      var failures: [String] = measured >= minimumTexts ? [] : ["Only \(measured) text views"]
      failures += truncated.map { "Text \($0) truncated" }
      for (index, line) in lines.enumerated() {
        if !content.contains(line.bounds) {
          failures.append("Text \(line.text) at \(line.bounds) leaves \(content)")
        }
        for other in lines.dropFirst(index + 1) where line.text != other.text {
          if Self.touches(line.bounds, other.bounds) {
            failures.append(
              "Text \(line.text) at \(line.bounds) touches \(other.text) at \(other.bounds)")
          }
        }
        for mark in marks {
          switch mark.kind {
          case .obstacle where Self.touches(line.bounds, mark.bounds):
            failures.append("Text \(line.text) at \(line.bounds) touches glyph at \(mark.bounds)")
          case .container
          where mark.bounds.intersects(line.bounds) && !mark.bounds.contains(line.bounds):
            failures.append("Text \(line.text) at \(line.bounds) crosses container \(mark.bounds)")
          default: break
          }
        }
      }
      return failures
    }

    private static func touches(_ first: CGRect, _ second: CGRect) -> Bool {
      let xGap = max(first.minX, second.minX) - min(first.maxX, second.maxX)
      let yGap = max(first.minY, second.minY) - min(first.maxY, second.maxY)
      return (yGap < 0 && xGap < 2) || (xGap <= 0 && yGap == 0)
    }
  }

  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: CGRect
  }

  private final class Probe {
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

  static func read(_ face: some View, size: CGSize) throws -> Reading {
    let probe = Probe()
    #if DEBUG
      let face = face.environment(\.recordsWidgetLayout, true)
    #endif
    let renderer = ImageRenderer(
      content: face.frame(width: size.width, height: size.height)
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
    _ = try #require(renderer.cgImage)
    let layouts = try #require(probe.layouts)
    return Reading(lines: try inkBounds(layouts), truncated: probe.truncated, marks: probe.marks)
  }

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
    probe.truncated = truncated
    return Color.clear
  }

  private static func record(
    _ probe: Probe, marks: [WidgetLayoutMarkKey.Mark], geometry: GeometryProxy
  ) -> some View {
    probe.marks = marks.map { Mark(kind: $0.kind, bounds: geometry[$0.bounds]) }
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
      return Line(text: cell.placement.id, bounds: bounds)
    }
  }
}

@MainActor
struct WidgetTextLayoutTests {
  @Test func resolvesTextOriginsBeforeCheckingInk() throws {
    let size = CGSize(width: 100, height: 48)
    let text = Text("MMMM").font(.system(size: 14))
    for (offset, overlaps) in [(0.0, true), (45, false)] {
      let face = ZStack(alignment: .leading) {
        text
        text.padding(.leading, offset)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      let reading = try WidgetTextLayout.read(face, size: size)
      #expect(reading.lines.count == 2)
      #expect(reading.violations(in: size, minimumTexts: 2).isEmpty == !overlaps)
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
      let face = Text("Full value").fixedSize()
        .frame(width: 24, height: 25).clipped().widgetLayoutMark(.container)
      let size = CGSize(width: 100, height: 48)
      let reading = try WidgetTextLayout.read(face, size: size)
      #expect(reading.marks.count == 1)
      #expect(reading.violations(in: size, minimumTexts: 1).contains { $0.contains("container") })
    #endif
  }
}
