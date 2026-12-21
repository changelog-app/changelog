import XCTest

extension ShippedFlowsTests {
  @MainActor
  func lockScreenWidgets(_ tour: QATour) {
    for mode in ["light", "dark", "night"] {
      tour.launch(mode, extra: lockWidgetArguments(mode: mode))
      for kind in LockWidgetKind.allCases where mode != "night" {
        tour.step("widget-lock-last-\(kind.rawValue)", audit: true, flow: "widget") {
          for state in LockWidgetKind.states {
            for family in ["circular", "inline"] {
              let id = kind.faceID(family: family, state: state)
              let face = tour.element(id)
              try tour.require(face)
              let labels = kind.spokenLabels(in: face)
              try tour.check(labels == [kind.spokenLabel(state: state)], "\(id): \(labels)")
            }
            if mode == "dark" { continue }
            tour.step("widget-lock-inline-duration", flow: "widget") {
              let kind = LockWidgetKind.feed
              let face = tour.element(kind.faceID(family: "inline", state: "idle"))
              try tour.require(face)
              let spoken = kind.spokenLabels(in: face)
              try tour.check(spoken == ["Last feed, 2 hours 5 minutes ago."], "\(spoken)")
              let text = try renderedText(in: face)
              try tour.check(text.filter { !$0.isWhitespace }.contains("2h5minago"), text)
            }
          }
          tour.note =
            "On device, check both families before Face ID. Tap to open Today. "
            + "Turn off Lock Screen Widgets under Allow Access When Locked and check for placeholders."
        }
      }
    }
  }
}
