import SwiftUI
import Testing

@testable import Core

@MainActor
struct RadialSlotControlTests {
  /// VoiceOver's list of times. Nothing draws the button again when a minute passes.
  @Test func actionsFollowTheTimeWithoutARedraw() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = QuickLogStore(
      journal: Journal(url: directory.appending(path: "events.jsonl")), publisher: .discarding)
    await store.refresh()
    // Three seconds from now it has run for more than 15 minutes.
    let start = CareEvent(date: .now - (15 * 60 - 3), kind: .nursingStart(side: .left))
    try #require(await store.save(start))

    let control = RadialSlotControl(
      slot: .stopNursing(start.id), store: store,
      face: SlotFace(title: "Stop nursing", glyph: "glyph-nurse", stop: true),
      label: "Stop nursing", id: "stopNursing", primary: {},
      shortcuts: ShortcutSettings(defaults: defaults))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
    window.rootViewController = UIHostingController(
      rootView: control.radialHost(RadialInteraction()))
    window.isHidden = false
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    let button = try #require(Self.button("stopNursing", in: window))
    func actions() -> [String]? { button.accessibilityCustomActions?.map(\.name) }
    #expect(actions() == ["Stop, ended 5 minutes ago"])

    // Each update of the view writes the label.
    button.accessibilityLabel = "Untouched"
    let clock = ContinuousClock()
    let limit = clock.now + .seconds(20)
    while actions()?.count == 1, clock.now < limit { try await Task.sleep(for: .milliseconds(100)) }
    #expect(actions() == ["Stop, ended 5 minutes ago", "Stop, ended 15 minutes ago"])
    #expect(button.accessibilityLabel == "Untouched")
  }

  private static func button(_ id: String, in view: UIView) -> UIView? {
    if view.accessibilityIdentifier == id { return view }
    return view.subviews.lazy.compactMap { button(id, in: $0) }.first
  }
}
