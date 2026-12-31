import CoreGraphics

/// The three round values of the growth chart.
struct GrowthScale: Equatable {
  let bottom: Double
  let step: Double

  /// From zero to the largest value.
  static func holding(_ input: GrowthChartLayout.Input) -> Self {
    let high = drawn(input).max() ?? 0
    return Self(bottom: 0, step: max((high / 2).rounded(.up), 1))
  }

  /// Everything drawn, so nothing is cut off.
  private static func drawn(_ input: GrowthChartLayout.Input) -> [Double] {
    let estimate = (input.shade?.low ?? []) + (input.shade?.high ?? [])
    return (input.points + input.curves.joined() + estimate).map(\.value)
  }

  var middle: Double { bottom + step }
  var top: Double { bottom + 2 * step }
  var range: Double { 2 * step }

  /// From tight to wide. For each range the readings go from low to high in the chart, whole numbers first.
  static func candidates(_ input: GrowthChartLayout.Input) -> [Self] {
    let values = drawn(input)
    let low = values.min() ?? 0
    let high = values.max() ?? 0
    var scales: [Self] = []
    for (step, grids) in steps(pounds: input.pounds, from: (high - low) / 2) {
      var seen: Set<Double> = []
      for grid in grids {
        var line = (low / grid + 0.0001).rounded(.down)
        while line >= 0, line * grid + 2 * step >= high {
          // One division: 5.65 stays 5.65.
          let bottom = grid < 1 ? line / (1 / grid).rounded() : line * grid
          if seen.insert(bottom).inserted { scales.append(Self(bottom: bottom, step: step)) }
          line -= 1
        }
      }
      if let first = scales.first, step > first.step * 64 { break }
    }
    return scales
  }

  private static func steps(pounds: Bool, from least: Double) -> [(Double, [Double])] {
    var steps: [(Double, [Double])] =
      pounds ? [(0.25, [0.25, 0.125]), (0.5, [0.5, 0.25])] : []
    var unit = pounds ? 1 : 0.1
    while unit < 1e6 {
      for factor in [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8] where !pounds || unit > 1 || factor != 1.5 {
        steps.append((factor * unit, [unit, unit / 2]))
      }
      unit *= 10
    }
    return steps.filter { $0.0 >= least * 0.999 }
  }
}

struct GrowthSegment: Equatable {
  let start: CGPoint
  let end: CGPoint

  /// The four sides of a rectangle.
  static func sides(of rect: CGRect) -> [Self] {
    let corners = [
      CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
      CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
    ]
    return zip(corners, corners.dropFirst() + [corners[0]]).map { Self(start: $0, end: $1) }
  }

  func touches(_ rect: CGRect) -> Bool {
    var first: CGFloat = 0
    var last: CGFloat = 1
    for (origin, delta, low, high) in [
      (start.x, end.x - start.x, rect.minX, rect.maxX),
      (start.y, end.y - start.y, rect.minY, rect.maxY),
    ] {
      if delta == 0 {
        if origin < low || origin > high { return false }
      } else {
        let ends = [(low - origin) / delta, (high - origin) / delta].sorted()
        first = max(first, ends[0])
        last = min(last, ends[1])
      }
    }
    return first <= last
  }

  func crosses(_ other: Self) -> Bool {
    func side(_ point: CGPoint, of line: Self) -> CGFloat {
      (line.end.x - line.start.x) * (point.y - line.start.y)
        - (line.end.y - line.start.y) * (point.x - line.start.x)
    }
    return side(start, of: other) * side(end, of: other) <= 0
      && side(other.start, of: self) * side(other.end, of: self) <= 0
  }
}

/// Readings and curves on the screen.
struct GrowthMarks: Equatable {
  /// The radius of a point with its line.
  static let dot = Pebble.Size.Trends.dot / 2

  /// What a leader may cross. The recorded path only if it hides the label's own line.
  enum Crossing: CaseIterable { case nothing, curves, path }

  private(set) var points: [CGPoint] = []
  let positions: [Double]
  private(set) var curves: [[CGPoint]] = []
  /// The lower and the upper edge of the estimate, or nothing.
  private(set) var shade: [[CGPoint]] = []
  private let width: CGFloat
  private let height: CGFloat
  private let days: Int
  private let scale: GrowthScale
  private let restsOnZero: Bool

  init(_ input: GrowthChartLayout.Input, height: CGFloat, scale: GrowthScale) {
    width = input.width
    self.height = height
    days = input.days
    self.scale = scale
    restsOnZero = input.restsOnZero
    positions = input.points.map(\.position)
    points = path(input.points)
    curves = input.curves.map(path)
    shade = input.shade.map { [path($0.low), path($0.high)] } ?? []
  }

  func path(_ points: [GrowthChartLayout.Point]) -> [CGPoint] {
    points.map { CGPoint(x: x($0.position), y: y($0.value)) }
  }

  func x(_ position: Double) -> CGFloat {
    Pebble.Size.Trends.growthInset + CGFloat(position)
      * GrowthChartLayout.dayWidth(width, days: days)
  }

  func y(_ value: Double) -> CGFloat {
    height * CGFloat((scale.top - value) / (scale.top - scale.bottom))
  }

  /// Points stay whole between the top and the bottom line, unless one rests on zero.
  var fits: Bool {
    points.allSatisfy {
      $0.y >= Self.dot + 1 && $0.y <= height - (restsOnZero ? 0 : Self.dot + 1)
    }
      && (curves + shade).allSatisfy {
        $0.allSatisfy { $0.y >= 1 && $0.y <= height - (restsOnZero ? 0 : 1) }
      }
  }

  /// Nothing drawn touches this text. A percentile label keeps nearer to its `own` line than to the others.
  func clear(_ rect: CGRect, own: Int? = nil) -> Bool {
    let dots = rect.insetBy(dx: -Self.dot - 2, dy: -Self.dot - 2)
    guard !points.contains(where: dots.contains) else { return false }
    let path = rect.insetBy(dx: -Pebble.Size.Trends.lineWidth, dy: -Pebble.Size.Trends.lineWidth)
    guard !Self.touch(points, path), !isShaded(rect.insetBy(dx: -2, dy: -2)) else { return false }
    return curves.enumerated().allSatisfy { line, curve in
      let space: CGFloat = own == nil ? 2 : line == own ? 1 : 4
      return !Self.touch(curve, rect.insetBy(dx: -space, dy: -space))
    }
  }

  private func isShaded(_ rect: CGRect) -> Bool {
    guard shade.count == 2, let first = shade[0].first, let low = shade[0].last,
      let high = shade[1].last, rect.maxX >= first.x, rect.minX <= low.x
    else { return false }
    if (shade + [[low, high]]).contains(where: { Self.touch($0, rect) }) { return true }
    // No edge touches it: all of it is inside, or nothing.
    let place = min(max(rect.midX, first.x), low.x)
    return Self.height(of: shade[1], at: place) < rect.midY
      && rect.midY < Self.height(of: shade[0], at: place)
  }

  func clear(_ leader: GrowthSegment, own: Int, crossing: Crossing) -> Bool {
    let box = CGRect(
      x: leader.start.x, y: min(leader.start.y, leader.end.y), width: 0,
      height: abs(leader.end.y - leader.start.y))
    let dots = box.insetBy(dx: -Self.dot - 2, dy: -Self.dot - 2)
    return !points.contains(where: dots.contains)
      && (crossing == .path || !Self.touch(points, box.insetBy(dx: -2, dy: -2)))
      && (crossing != .nothing
        || curves.enumerated().allSatisfy { $0.offset == own || !Self.touch($0.element, box) })
  }

  private static func touch(_ line: [CGPoint], _ rect: CGRect) -> Bool {
    zip(line, line.dropFirst()).contains { start, end in
      end.x >= rect.minX && start.x <= rect.maxX
        && GrowthSegment(start: start, end: end).touches(rect)
    }
  }

  func height(_ line: Int, at place: CGFloat) -> CGFloat {
    Self.height(of: curves[line], at: place)
  }

  static func height(of curve: [CGPoint], at place: CGFloat) -> CGFloat {
    guard let next = curve.firstIndex(where: { $0.x >= place }) else { return curve.last?.y ?? 0 }
    guard next > 0, curve[next].x > curve[next - 1].x else { return curve[next].y }
    let (start, end) = (curve[next - 1], curve[next])
    return start.y + (end.y - start.y) * (place - start.x) / (end.x - start.x)
  }

  /// The highest and lowest place of a curve above this part of the chart.
  func extent(_ line: Int, in span: ClosedRange<CGFloat>) -> (low: CGFloat, high: CGFloat) {
    let inside = curves[line].filter { span.contains($0.x) }.map(\.y)
    let ends = [span.lowerBound, span.upperBound].map { height(line, at: $0) }
    return ((inside + ends).min() ?? 0, (inside + ends).max() ?? 0)
  }
}
