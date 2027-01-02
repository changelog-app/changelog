import Core
import SwiftUI
import Testing
import WidgetKit

/// Each change starts inside an animation, as iOS does between two timeline entries. Every check also runs without the
/// shared modifier and has to see the animation there, or it would prove nothing.
@MainActor
struct WidgetMotionTests {
  private static let now = Date(timeIntervalSince1970: 1_767_268_800)
  private static let snapshot = SyntheticWidget.idle.snapshot(now: now)

  @Test func aNewMinuteIsNotAnimated() async throws {
    try await Self.expectStill(
      from: CareWidgetEntry(date: Self.now, content: .ready(Self.snapshot)),
      to: CareWidgetEntry(date: Self.now + 60, content: .ready(Self.snapshot)))
  }

  @Test func aConfirmationInTheSameMinuteIsNotAnimated() async throws {
    try await Self.expectStill(from: Self.quickLog(logged: false), to: Self.quickLog(logged: true))
  }

  @Test func theTimersStateAndSwitchedAreNotAnimated() async throws {
    let left = Self.timer(.left).shown
    try await Self.expectStill(from: left, to: Self.timer(.right).shown)
    try await Self.expectStill(from: left, to: Self.timer(.left, switched: true).shown)
    #expect(left != Self.timer(nil, kind: nil).shown)
  }

  @Test(arguments: [false, true])
  func marksAppearAndDisappearAtOnce(appear: Bool) async throws {
    let empty = CareWidgetEntry(date: Self.now, content: .empty)
    let full = CareWidgetEntry(date: Self.now, content: .ready(Self.snapshot))
    try await Self.expectAtOnce(from: appear ? empty : full, to: appear ? full : empty) {
      CareWidgetFace(content: $0.content, now: $0.date, family: .systemMedium, palette: .light)
    }
  }

  @Test(arguments: [false, true])
  func loggedAppearsAndDisappearsAtOnce(appear: Bool) async throws {
    try await Self.expectAtOnce(
      from: Self.quickLog(logged: !appear), to: Self.quickLog(logged: appear)
    ) {
      QuickLogFace(
        content: $0.care.content, now: $0.date, family: .systemMedium, palette: .light,
        slots: $0.slots, confirmation: $0.confirmation)
    }
  }

  private static func quickLog(logged: Bool) -> QuickLogWidgetEntry {
    QuickLogWidgetEntry(
      care: CareWidgetEntry(date: now, content: .ready(snapshot)), slots: [],
      confirmation: logged ? QuickLogConfirmation(bottle: 1, expiry: now + 60) : nil)
  }

  private static func timer(
    _ side: Side?, kind: FeedTimerKind? = .nursing, switched: Bool = false
  ) -> FeedTimerFace {
    FeedTimerFace(
      sessionID: "00000000-0000-4000-8000-000000000001", kind: kind,
      state: .init(startedAtMs: 1_767_268_000_000, endedAtMs: nil, side: side), switched: switched)
  }
}

extension WidgetMotionTests {
  /// What a view inside the face gets to know of the change.
  private static func expectStill<Value: Equatable>(from old: Value, to new: Value) async throws {
    for still in [true, false] {
      let seen = Seen()
      let stage = Stage(old, still: still) { Probe(value: $0, seen: seen) }
      try await stage.settle()
      seen.animated = []
      stage.change(to: new)
      try await stage.settle()
      #expect(seen.animated == [!still])
      #expect((seen.content == .identity) == still)
    }
  }

  /// Early in a slow animation the face already has to look like one that started with the new entry.
  private static func expectAtOnce<Value: Equatable>(
    from old: Value, to new: Value, @ViewBuilder face: @escaping (Value) -> some View
  ) async throws {
    let fresh = Stage(new, still: true, face: face)
    try await fresh.settle()
    let expected = try fresh.pixels()
    for still in [true, false] {
      let stage = Stage(old, still: still, face: face)
      try await stage.settle()
      #expect(try stage.pixels() != expected)
      stage.change(to: new)
      try await stage.settle()
      #expect(try (stage.pixels() == expected) == still)
    }
  }

  private final class Seen {
    var animated: [Bool] = []
    var content: ContentTransition?
  }

  private struct Probe<Value>: UIViewRepresentable {
    let value: Value
    let seen: Seen

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
      seen.animated.append(context.transaction.animation != nil)
      seen.content = context.environment.contentTransition
    }
  }

  @Observable
  fileprivate final class Model<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
  }

  private struct Scene<Value: Equatable, Face: View>: View {
    let model: Model<Value>
    let still: Bool
    let face: (Value) -> Face

    var body: some View {
      if still {
        face(model.value).widgetSurface(.clear, entry: model.value)
      } else {
        face(model.value)
      }
    }
  }

  @MainActor
  private final class Stage<Value: Equatable> {
    private let model: Model<Value>
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 338, height: 158))

    init(_ value: Value, still: Bool, @ViewBuilder face: @escaping (Value) -> some View) {
      model = Model(value)
      window.rootViewController = UIHostingController(
        rootView: Scene(model: model, still: still, face: face).ignoresSafeArea())
      window.isHidden = false
      window.layoutIfNeeded()
    }

    func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

    func change(to value: Value) { withAnimation(.linear(duration: 20)) { model.value = value } }

    func pixels() throws -> [UInt8] {
      let image = UIGraphicsImageRenderer(bounds: window.bounds).image {
        window.layer.render(in: $0.cgContext)
      }
      return try WidgetRaster.rgba(#require(image.cgImage))
    }
  }
}
