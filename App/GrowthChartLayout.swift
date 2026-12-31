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

  struct Rank: Equatable {
    var frame: CGRect
    /// From the label to its line, if the label has no room beside it.
    var leader: GrowthSegment?
  }

  let width: CGFloat
  let height: CGFloat
  let days: Int
  let scale: GrowthScale
  let scaleLabels: [CGRect]
  let reading: CGRect
  private(set) var ranks: [Rank?] = []
  /// Nil: no room inside the chart.
  private(set) var credit: CGRect?
  private let marks: GrowthMarks
  private let bottomLabels: CGFloat

  static let labelGap: CGFloat = 3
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
        Self.best(near.lazy.map { Place(input, height: tried, scale: $0, top: true) }, input)
        ?? Self.best(low.lazy.map { Place(input, height: tried, scale: $0, top: false) }, input)
      if let found {
        let wider =
          found.isComplete
          ? nil
          : Self.best(
            scales.lazy.filter { $0.range > found.scale.range }
              .map { Place(input, height: tried, scale: $0, top: true) }, input)
        self = wider.flatMap { $0.isComplete ? $0 : nil } ?? found
        return
      }
      guard input.grows, height < Self.tallest else { break }
      height += 20
    }
    let wide = scales.lazy.map { Place(input, height: height, scale: $0, top: true) }
    self =
      Self.best(wide, input)
      ?? Self(
        input,
        wide.first(where: \.isReadable)
          ?? Place(input, height: height, scale: tightest, top: true))
  }

  /// The first scale with room for all labels. If only a percentile label has none, a few more scales are tried.
  private static func best(_ places: some Sequence<Place>, _ input: Input) -> Self? {
    var first: Self?
    var tries = 0
    for place in places where place.isClear {
      let layout = Self(input, place)
      if layout.isComplete { return layout }
      first = first ?? layout
      tries += 1
      if tries == 12 { break }
    }
    return first
  }

  private var isComplete: Bool { !ranks.contains(nil) }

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
      // The middle one has the least room.
      for order in [[1, 2, 0], [0, 2, 1], [2, 1, 0], [0, 1, 2]] {
        ranks = [nil, nil, nil]
        for line in order { ranks[line] = rank(line, size: input.ranks[line]) }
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

  /// Only labels the outline would touch move.
  func ranks(selected day: Int?) -> [Rank?] {
    guard let day else { return ranks }
    let sides = GrowthSegment.sides(of: outline(day))
    var moved = self
    for (line, rank) in ranks.enumerated() {
      guard let rank, sides.contains(where: { rank.touches($0) }) else { continue }
      moved.ranks[line] = moved.rank(line, size: rank.frame.size, avoiding: sides) ?? rank
    }
    return moved.ranks
  }

  // MARK: Percentile labels

  /// The free place beside its own line nearest to the right end. Too tight: farther away with a leader.
  private func rank(_ line: Int, size: CGSize, avoiding sides: [GrowthSegment] = []) -> Rank? {
    let curve = marks.curves[line]
    guard let first = curve.first, let last = curve.last else { return nil }
    let left = max(first.x, size.width / 2 + 4)
    let right = max(min(last.x, width - size.width / 2 - 4), left)
    let start = min(max(width * 0.82, left), right)
    let centers = stride(from: left, through: right, by: 4)
      .sorted { abs($0 - start) < abs($1 - start) }
    let above = line == 0 ? [false, true] : [true, false]
    let grid = [0, height / 2, height].map {
      GrowthSegment(start: CGPoint(x: 0, y: $0), end: CGPoint(x: width, y: $0))
    }
    let others = ranks.enumerated().filter { $0.offset != line }.compactMap(\.element)
    for crossing in GrowthMarks.Crossing.allCases {
      for distance: CGFloat in [2, 14, 22, 32, 44, 58, 76, 96]

      where crossing == .nothing || distance > 2 {
        for center in centers {
          for high in above {
            let rank = place(line, size: size, center: center, above: high, distance: distance)
            let taken = scaleLabels + [reading, credit].compactMap(\.self) + others.map(\.frame)
            guard rank.frame.minY >= 1, rank.frame.maxY <= height - 1,
              marks.clear(rank.frame, own: line),
              !taken.contains(where: { $0.insetBy(dx: -3, dy: -1).intersects(rank.frame) }),
              !(grid + sides).contains(where: { rank.touches($0, leader: sides.contains($0)) }),
              !others.compactMap(\.leader).contains(where: { rank.touches($0) }),
              rank.leader.map({ leader in
                marks.clear(leader, own: line, crossing: crossing)
                  && !taken.contains { leader.touches($0) }
              }) ?? true
            else { continue }
            return rank
          }
        }
      }
    }
    return nil
  }

  private func place(
    _ line: Int, size: CGSize, center: CGFloat, above: Bool, distance: CGFloat
  ) -> Rank {
    let span = (center - size.width / 2)...(center + size.width / 2)
    let (low, high) = marks.extent(line, in: span)
    let top = above ? low - distance - size.height : high + distance
    let frame = CGRect(
      x: span.lowerBound, y: top, width: size.width, height: size.height)
    guard distance > 2 else { return Rank(frame: frame) }
    let end = CGPoint(x: center, y: marks.height(line, at: center))
    return Rank(
      frame: frame,
      leader: GrowthSegment(
        start: CGPoint(x: center, y: above ? frame.maxY : frame.minY), end: end))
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

extension GrowthChartLayout.Rank {
  func touches(_ segment: GrowthSegment, leader checksLeader: Bool = true) -> Bool {
    segment.touches(frame.insetBy(dx: -2, dy: -1))
      || checksLeader && leader.map { $0.crosses(segment) } ?? false
  }
}
