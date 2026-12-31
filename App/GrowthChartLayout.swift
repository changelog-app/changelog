import CoreGraphics

/// Where everything in the growth chart stands: the scale, the reading and all labels. Zero is the top line at the left
/// edge of the screen. The selected day is no input, so nothing moves when someone goes through the days.
struct GrowthChartLayout: Equatable {
  struct Point: Equatable {
    /// In days from the start of the period.
    let position: Double
    let value: Double
  }

  /// The lower and upper limit of an estimate, both from left to right.
  struct Shade: Equatable {
    var low: [Point]
    var high: [Point]
  }

  struct Input {
    var width: CGFloat
    var height: CGFloat
    /// At the largest text sizes: taller instead of a wider scale.
    var grows = false
    let days: Int
    let points: [Point]
    /// The 25th, 50th and 75th percentile from bottom to top, or none.
    var curves: [[Point]] = []
    /// Drawn below everything. Words keep clear of it.
    var shade: Shade?
    var pounds = false
    /// The size of a scale label.
    let label: (Double) -> CGSize
    /// The widest reading of all days that can be selected, with the spare line.
    let reading: CGSize
    var ranks: [CGSize] = []
    var credit: CGSize?
    /// A reading far smaller than the others stands on the zero line: no scale can lift it.
    fileprivate(set) var restsOnZero = false
  }

  let width: CGFloat
  let height: CGFloat
  let days: Int
  let scale: GrowthScale
  let scaleLabels: [CGRect]
  let reading: CGRect
  /// The name of each line, in its line. Nil: no free place.
  private(set) var ranks: [CGRect?] = []
  /// Nil: no room inside the chart.
  private(set) var credit: CGRect?
  private let marks: GrowthMarks
  private let bottomLabels: CGFloat

  static let labelGap: CGFloat = 3
  /// How far a line stops before its name.
  static let nameGap: CGFloat = 3
  private static let readingTop: CGFloat = 6
  private static let compactReadingTop: CGFloat = 3
  static let compactHeight: CGFloat = 220
  private static let tallest: CGFloat = 640

  init(_ input: Input) {
    var input = input
    let scales = GrowthScale.candidates(input)
    func firstFit() -> GrowthScale? {
      scales.first { GrowthMarks(input, height: input.height, scale: $0).fits }
    }
    var fit = firstFit()
    if fit == nil {
      input.restsOnZero = true
      fit = firstFit()
    }
    let tightest = fit ?? .holding(input)
    let near = scales.filter { $0.range <= tightest.range * 2.001 }
    // The same scales with the readings high in the chart.
    let low = near.sorted { ($0.range, $0.bottom) < ($1.range, $1.bottom) }
    var height = input.height
    while true {
      let tried = height
      let found =
        near.lazy.map { Place(input, height: tried, scale: $0, top: true) }.first(where: \.isClear)
        ?? low.lazy.map { Place(input, height: tried, scale: $0, top: false) }
        .first(where: \.isClear)
      if let found {
        self = Self(input, found)
        return
      }
      guard input.grows, height < Self.tallest else { break }
      height += 20
    }
    let wide = scales.lazy.map { Place(input, height: height, scale: $0, top: true) }
    self = Self(
      input,
      wide.first(where: \.isClear) ?? wide.first(where: \.isReadable)
        ?? Place(input, height: height, scale: tightest, top: true))
  }

  private init(_ input: Input, _ found: Place) {
    width = input.width
    height = found.height
    days = input.days
    scale = found.scale
    scaleLabels = found.labels
    reading = found.reading
    marks = found.marks
    bottomLabels = max(found.labels[2].height, input.credit?.height ?? 0) + Self.labelGap
    if let size = input.credit {
      let frame = CGRect(
        x: width - Pebble.Spacing.readingInset - size.width,
        y: height - Self.labelGap - size.height, width: size.width, height: size.height)
      let taken = scaleLabels + [reading]
      if marks.clear(frame), !taken.contains(where: { $0.intersects(frame) }) { credit = frame }
    }
    if input.ranks.count == 3, marks.curves.count == 3 {
      ranks = [nil, nil, nil]
      // The middle one has the least room.
      for order in [[1, 2, 0], [0, 2, 1], [2, 1, 0], [0, 1, 2]] {
        var placed: [CGRect?] = [nil, nil, nil]
        for line in order { placed[line] = name(line, size: input.ranks[line], others: placed) }
        if placed.count(where: { $0 != nil }) > ranks.count(where: { $0 != nil }) { ranks = placed }
        if !ranks.contains(nil) { break }
      }
    }
  }

  // MARK: Days

  private var dayWidth: CGFloat { Self.dayWidth(width, days: days) }

  static func dayWidth(_ width: CGFloat, days: Int) -> CGFloat {
    (width - 2 * Pebble.Size.Trends.growthInset) / CGFloat(max(days, 1))
  }

  func x(_ position: Double) -> CGFloat { marks.x(position) }
  var points: [CGPoint] { marks.points }
  var curves: [[CGPoint]] { marks.curves }
  /// The lower and the upper edge, or nothing.
  var shade: [[CGPoint]] { marks.shade }

  /// In all time a day is too narrow to hit: near a reading, its day.
  func day(at location: CGFloat, nearReadings: Bool) -> Int {
    let tapped = Double((location - Pebble.Size.Trends.growthInset) / dayWidth)
    let near = marks.positions.min { abs($0 - tapped) < abs($1 - tapped) }
      .flatMap { abs($0 - tapped) * dayWidth <= Pebble.Size.minTapTarget / 2 ? $0 : nil }
    let position = (nearReadings ? near : nil) ?? tapped
    return min(max(Int(position.rounded(.down)), 0), days - 1)
  }

  // MARK: Selected day

  /// Clear of the reading and of the labels at the bottom, as far as the readings of that day allow.
  func outline(_ day: Int) -> CGRect {
    let width = max(dayWidth, Pebble.Size.Trends.columnWidth)
    let center = Pebble.Size.Trends.growthInset + (CGFloat(day) + 0.5) * dayWidth
    let left = min(max(center - width / 2, 1), self.width - width - 1)
    let atTop = reading.midY < height / 2
    var top = atTop ? reading.maxY + 4 : 4
    var bottom = atTop ? height - bottomLabels - 5 : reading.minY - 4
    let room = GrowthMarks.dot + 5
    for (position, point) in zip(marks.positions, marks.points)
    where Int(position.rounded(.down)) == day {
      top = min(top, max(point.y - room, 1))
      bottom = max(bottom, min(point.y + room, height - 1))
    }
    return CGRect(x: left, y: top, width: width, height: bottom - top)
  }

  /// Only names the outline would touch move. Without another free place they go.
  func ranks(selected day: Int?) -> [CGRect?] {
    guard let day else { return ranks }
    let sides = GrowthSegment.sides(of: outline(day))
    let touched = ranks.map { name in name.map { Self.touches(sides, $0) } ?? false }
    var moved = zip(ranks, touched).map { $1 ? nil : $0 }
    for (line, frame) in ranks.enumerated() where touched[line] {
      moved[line] = frame.flatMap { name(line, size: $0.size, others: moved, avoiding: sides) }
    }
    return moved
  }

  // MARK: Names of the lines

  /// The lines, each with a gap where its own name stands.
  func curves(around names: [CGRect?]) -> [[CGPoint]] {
    curves.enumerated().flatMap { line, curve in
      guard names.indices.contains(line), let name = names[line] else { return [curve] }
      return GrowthMarks.cut(curve, from: name.minX - Self.nameGap, to: name.maxX + Self.nameGap)
    }
  }

  static func touches(_ segments: [GrowthSegment], _ name: CGRect) -> Bool {
    segments.contains { $0.touches(name.insetBy(dx: -2, dy: -1)) }
  }

  /// The free place in its own line nearest to the right end. Some of the line shows on both sides.
  private func name(
    _ line: Int, size: CGSize, others: [CGRect?], avoiding sides: [GrowthSegment] = []
  ) -> CGRect? {
    guard let first = curves[line].first, let last = curves[line].last else { return nil }
    let (edge, end) = (Pebble.Spacing.readingInset, Pebble.Size.Trends.growthInset)
    let left = max(first.x + end, edge) + size.width / 2
    let right = min(last.x - end, width - edge) - size.width / 2
    let grid = [0, height / 2, height].map {
      GrowthSegment(start: CGPoint(x: 0, y: $0), end: CGPoint(x: width, y: $0))
    }
    let taken = (scaleLabels + [reading, credit] + others).compactMap(\.self)
    for center in stride(from: right, through: left, by: -2) {
      let frame = CGRect(
        x: center - size.width / 2, y: marks.height(line, at: center) - size.height / 2,
        width: size.width, height: size.height)
      guard frame.minY >= 1, frame.maxY <= height - 1, marks.clear(frame, own: line),
        !taken.contains(where: { $0.insetBy(dx: -3, dy: -1).intersects(frame) }),
        !Self.touches(grid + sides, frame)
      else { continue }
      return frame
    }
    return nil
  }

  // MARK: Shade

  /// How far the shade fades out before its right end. A narrow one stays visible at today.
  static func shadeFade(width: CGFloat) -> CGFloat {
    min(Pebble.Size.Trends.shadeFade, width / 4)
  }

  /// One try: a scale and a corner for the reading.
  private struct Place {
    let height: CGFloat
    let scale: GrowthScale
    let marks: GrowthMarks
    let labels: [CGRect]
    let reading: CGRect

    init(_ input: Input, height: CGFloat, scale: GrowthScale, top: Bool) {
      let inset = Pebble.Spacing.readingInset
      self.height = height
      self.scale = scale
      marks = GrowthMarks(input, height: height, scale: scale)
      labels = zip([scale.top, scale.middle, scale.bottom], [0, height / 2, height]).map {
        let size = input.label($0)
        return CGRect(
          x: inset, y: $1 - GrowthChartLayout.labelGap - size.height, width: size.width,
          height: size.height)
      }
      let above = height < compactHeight ? compactReadingTop : readingTop
      reading = CGRect(
        x: inset, y: top ? above : labels[2].minY - 2 - input.reading.height,
        width: input.reading.width, height: input.reading.height)
    }

    var isClear: Bool { isReadable && marks.clear(labels[2]) }

    /// A first reading on the zero line can't avoid the lowest label. All other words stay clear of it.
    var isReadable: Bool {
      marks.fits && reading.minY > 0 && !labels.contains { $0.intersects(reading) }
        && (labels.prefix(2) + [reading]).allSatisfy { marks.clear($0) }
    }
  }
}
