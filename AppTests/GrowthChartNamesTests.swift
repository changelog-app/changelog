import CoreGraphics
import Testing

struct GrowthChartNamesTests {
  private typealias Point = GrowthChartLayout.Point

  /// Three straight lines across the whole screen, 1, 2 and 3 above the start.
  private func layout(_ values: [(Double, Double)] = [], names: Bool = true) -> GrowthChartLayout {
    GrowthChartLayout(
      .init(
        width: 402, height: 270, days: 7,
        points: values.map { Point(position: $0.0, value: $0.1) },
        curves: [1.0, 2, 3].map { line in
          [-1.0, 8].map { Point(position: $0, value: Self.value(line, $0)) }
        },
        label: { _ in CGSize(width: 40, height: 16) }, reading: CGSize(width: 90, height: 50),
        ranks: names ? Array(repeating: CGSize(width: 30, height: 16), count: 3) : []))
  }

  private static func value(_ line: Double, _ position: Double) -> Double {
    line + 4 + position * 0.05
  }

  private func height(_ curve: [CGPoint], at place: CGFloat) -> CGFloat {
    let (start, end) = (curve[0], curve[1])
    return start.y + (end.y - start.y) * (place - start.x) / (end.x - start.x)
  }

  @Test func nameStandsInItsLineAtTheRightEnd() throws {
    let layout = layout()
    for (name, curve) in zip(layout.ranks, layout.curves) {
      let name = try #require(name)
      #expect(abs(name.midY - height(curve, at: name.midX)) < 0.01)
      #expect(name.maxX <= 378)
    }
    #expect(layout.ranks.contains { $0?.maxX == 378 })
  }

  @Test func onlyItsOwnLineHasAGap() throws {
    let layout = layout()
    let name = try #require(layout.ranks[1])
    let lines = layout.curves(around: [nil, name, nil])
    #expect(lines.count == 4)
    #expect(lines.first == layout.curves[0] && lines.last == layout.curves[2])
    let (left, right) = (try #require(lines[1].last), try #require(lines[2].first))
    #expect(left.x == name.minX - 3 && right.x == name.maxX + 3)
    #expect(lines[1].first == layout.curves[1].first && lines[2].last == layout.curves[1].last)
    for end in [left, right] {
      #expect(abs(end.y - height(layout.curves[1], at: end.x)) < 0.01)
    }
  }

  @Test func nameSlidesOnlyAsFarAsNeeded() throws {
    let free = try #require(layout().ranks[1])
    let blocked = layout([(6.6, Self.value(2, 6.6))])
    let name = try #require(blocked.ranks[1])
    let point = blocked.points[0]
    #expect(name.maxX < free.maxX)
    #expect((GrowthMarks.dot + 2...GrowthMarks.dot + 4).contains(point.x - name.maxX))
    #expect(abs(name.midY - height(blocked.curves[1], at: name.midX)) < 0.01)
  }

  /// The measured line hides the 50th everywhere.
  @Test func nameWithoutAFreePlaceIsLeftOut() {
    let values = [0, 3, 6.99].map { ($0, Self.value(2, $0)) }
    let layout = layout(values)
    #expect(layout.ranks[0] != nil && layout.ranks[1] == nil && layout.ranks[2] != nil)
    #expect(layout.curves(around: [nil, layout.ranks[1], nil]) == layout.curves)
    #expect(layout.scale == self.layout(values, names: false).scale)
    #expect(
      PercentileText.spokenKey(.weight, lines: !layout.curves.isEmpty)
        .hasSuffix("25th, 50th and 75th percentiles."))
  }

  @Test(arguments: [(40.0, 10.0), (96, 24), (200, 24)])
  func shadeFadesOverAQuarterAtMost(width: CGFloat, fade: CGFloat) {
    #expect(GrowthChartLayout.shadeFade(width: width) == fade)
  }
}
