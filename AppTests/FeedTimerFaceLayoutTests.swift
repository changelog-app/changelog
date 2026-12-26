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
      let timerState = FeedTimerAttributes.ContentState(
        startedAtMs: end - duration * 60_000, endedAtMs: stopped ? end : nil)
      for kind: FeedTimerKind? in [.nursing, .pumping, nil] {
        let face = FeedTimerFace(
          sessionID: "00000000-0000-4000-8000-000000000001", kind: kind, state: timerState)
        try checkCards(face, sizes: sizes, options: options, state: state)
        if kind == .nursing && !stopped && duration == 14 {
          var switched = face
          switched.switched = true
          try checkCards(switched, sizes: sizes, options: options, state: "switched")
        }
        let name = "\(state), \(String(describing: kind))"
        try check(
          face.compactLeading, sizes: sizes.compact, count: 0, options: options,
          context: "Island leading, \(name)", expectsGlyph: kind != nil)
        try check(
          face.compactTrailing, sizes: sizes.compact, count: 1, options: options,
          context: "Island trailing, \(name)")
        try check(
          face.minimal, sizes: sizes.minimal, count: kind == nil ? 1 : 0,
          options: options, context: "Island minimal, \(name)", expectsGlyph: kind != nil)
      }
    }
  }

  private func checkCards(
    _ face: FeedTimerFace, sizes: WidgetSizes.ActivitySizes,
    options: WidgetTextLayout.Configuration,
    state: String
  ) throws {
    var count = face.kind == nil ? 1 : 2
    if face.state.endedAtMs == nil {
      if face.kind == .nursing { count += 2 }
      if face.kind == .pumping { count += 1 }
    }
    let name = "\(state), \(String(describing: face.kind))"
    try check(
      face.card(expanded: false), sizes: sizes.card, count: count, options: options,
      context: "Lock Screen card, \(name)")
    try check(
      face.card(expanded: true), sizes: sizes.expanded, count: count, options: options,
      context: "Island expanded, \(name)")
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
