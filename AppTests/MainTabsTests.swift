import Observation
import SwiftUI
import Testing

@testable import Core

/// New content for a page draws it, and takes the keyboard and the input of a drawer that is open there.
@MainActor
struct MainTabsTests {
  @Observable final class Root {
    var part = 0
  }

  private struct Tabs: View {
    let routing: MainScreenRouting
    let root: Root
    let gives: (MainPage) -> Void

    var body: some View {
      MainTabs(routing: routing, isErasing: false, parts: [root.part]) { content($0) }
    }

    private func content(_ page: MainPage) -> Text {
      gives(page)
      return Text(page.title)
    }
  }

  @Test func onlyAPartFromTheRootGivesPagesNewContent() async throws {
    let (routing, root) = (MainScreenRouting(), Root())
    var given: [MainPage] = []
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = UIHostingController(
      rootView: Tabs(routing: routing, root: root) { given.append($0) })
    window.isHidden = false
    window.layoutIfNeeded()
    func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
    try await settle()
    #expect(given.contains(.today))
    routing.select(.trends)
    try await settle()
    #expect(given.contains(.trends))

    // As each save does it: + goes off and on.
    given = []
    for canAdd in [true, false, true] {
      routing.canAdd = canAdd
      try await settle()
    }
    #expect(given == [], "Redraws of a whole page for one save")

    root.part += 1
    try await settle()
    #expect(Set(given) == [.today, .trends])
  }
}
