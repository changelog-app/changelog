import SwiftUI
import Testing

@MainActor
struct FeedTimerFaceLayoutTests {
  @Test(arguments: ["en_US", "en_GB"], [LegibilityWeight.regular, .bold])
  func timerFaces(locale: String, weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: locale, weight: weight)
    let sizes = try #require(WidgetSizes.activity)
    let end = Int(Date.now.timeIntervalSince1970 * 1_000)
    for (state, duration, stopped) in [
      ("running", 14, false), ("long running", 860, false), ("stopped", 860, true),
    ] {
      let elapsed = ElapsedTimer(
        state: .init(startedAtMs: end - duration * 60_000, endedAtMs: stopped ? end : nil))
      for kind: FeedTimerKind? in [.nursing, .pumping, nil] {
        let name = "\(state), \(String(describing: kind))"
        let count = kind == nil ? 1 : 2
        try check(
          FeedTimerCard(kind: kind, elapsed: elapsed), sizes: sizes.card, count: count,
          options: options, context: "Lock Screen card, \(name)")
        let regions: [(FeedTimerIslandFace.Region, [[CGFloat]])] = [
          (.expanded, sizes.expanded), (.leading, sizes.compact), (.trailing, sizes.compact),
          (.minimal, sizes.minimal),
        ]
        for (region, dimensions) in regions {
          let expected =
            switch region {
            case .expanded: count
            case .leading: 0
            case .trailing: 1
            case .minimal: kind == nil ? 1 : 0
            }
          try check(
            FeedTimerIslandFace(kind: kind, elapsed: elapsed, region: region),
            sizes: dimensions, count: expected, options: options,
            context: "Island \(region), \(name)",
            expectsGlyph: kind != nil && (region == .leading || region == .minimal))
        }
      }
    }
  }

  private func check(
    _ view: some View, sizes: [[CGFloat]], count: Int, options: WidgetTextLayout.Configuration,
    context: String, expectsGlyph: Bool = false
  ) throws {
    #expect(sizes.count == 2)
    for dimensions in sizes {
      try #require(dimensions.count == 2)
      let size = CGSize(width: dimensions[0], height: dimensions[1])
      for typeSize in DynamicTypeSize.allCases where typeSize >= .large {
        try options.check(
          view, size: size, minimum: count, typeSize: typeSize, context: context,
          expectsGlyph: expectsGlyph)
      }
    }
  }
}
