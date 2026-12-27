import Core
import SwiftUI
import Testing

@MainActor
struct FeedTimerFaceLayoutTests {
  /// No clock time on these faces, so 12 or 24 hours changes nothing.
  @Test(arguments: [LegibilityWeight.regular, .bold])
  func timerFaces(weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: "en_US", weight: weight)
    let sizes = try #require(WidgetSizes.activity)
    let end = Int(Date.now.timeIntervalSince1970 * 1_000)
    for (state, duration, stopped) in [
      ("running", 14, false), ("long running", 860, false), ("stopped", 860, true),
    ] {
      let faces: [(FeedTimerKind?, Side?)] = [
        (.nursing, .left), (.nursing, .right), (.nursing, .both), (.nursing, nil), (.pumping, nil),
        (nil, nil),
      ]
      for (kind, side) in faces {
        let timerState = FeedTimerAttributes.ContentState(
          startedAtMs: end - duration * 60_000, endedAtMs: stopped ? end : nil, side: side)
        let face = FeedTimerFace(
          sessionID: "00000000-0000-4000-8000-000000000001", kind: kind, state: timerState)
        try checkCards(face, sizes: sizes, options: options, state: state)
        if kind == .nursing && !stopped && duration == 14 {
          var switched = face
          switched.switched = true
          try checkCards(switched, sizes: sizes, options: options, state: "switched")
        }
        let name = "\(state), \(String(describing: kind)), \(String(describing: side))"
        let glyph: Set<String> = kind == nil ? [] : ["kind glyph"]
        try check(
          face.compactLeading, sizes: sizes.compact, elements: glyph, options: options,
          context: "Island leading, \(name)", expectsGlyph: kind != nil)
        try check(
          face.compactTrailing, sizes: sizes.compact, elements: ["time"], options: options,
          context: "Island trailing, \(name)")
        try check(
          face.minimal, sizes: sizes.minimal, elements: kind == nil ? ["time"] : glyph,
          options: options, context: "Island minimal, \(name)", expectsGlyph: kind != nil,
          known: kind == nil && duration > 600 ? "time truncated" : nil)
      }
    }
  }

  private func checkCards(
    _ face: FeedTimerFace, sizes: WidgetSizes.ActivitySizes,
    options: WidgetTextLayout.Configuration,
    state: String
  ) throws {
    var elements: Set<String> = ["time"]
    if let kind = face.kind {
      elements.formUnion(["kind glyph", "kind label"])
      if face.state.endedAtMs == nil {
        elements.formUnion(["stop glyph", "stop label"])
        if kind == .nursing { elements.insert("switch label") }
        if face.switched { elements.insert("checkmark") }
      }
    }
    let name =
      "\(state), \(String(describing: face.kind)), \(String(describing: face.state.side))"
    try check(
      face.card(expanded: false), sizes: sizes.card, elements: elements, options: options,
      context: "Lock Screen card, \(name)")
    try check(
      face.card(expanded: true), sizes: sizes.expanded, elements: elements, options: options,
      context: "Island expanded, \(name)")
  }

  private func check(
    _ view: some View, sizes: [[CGFloat]], elements: Set<String>,
    options: WidgetTextLayout.Configuration,
    context: String, expectsGlyph: Bool = false, known: String? = nil
  ) throws {
    #expect(sizes.count == 2)
    let texts = elements.count { $0 == "time" || $0.hasSuffix("label") }
    for dimensions in sizes {
      try #require(dimensions.count == 2)
      let size = CGSize(width: dimensions[0], height: dimensions[1])
      for typeSize in DynamicTypeSize.allCases where typeSize >= .large {
        try options.check(
          view, size: size, minimum: texts, typeSize: typeSize, context: context,
          expectsGlyph: expectsGlyph, elements: elements,
          known: size.width < 40 ? known : nil)  // Listed on #671: only the smaller of the two slots.
      }
    }
  }
}
