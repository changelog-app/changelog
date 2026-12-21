import XCTest

extension ShippedFlowsTests {
  @MainActor
  func lockScreenWidgets(_ tour: QATour) {
    for mode in ["light", "dark", "night"] {
      tour.launch(mode, extra: lockWidgetArguments(mode: mode))
      if mode != "dark" {
        tour.step("widget-lock-inline-duration", flow: "widget") {
          let kind = LockWidgetKind.feed
          let face = tour.element(kind.faceID(family: "inline", state: "idle"))
          try tour.require(face)
          let spoken = kind.spokenLabels(in: face)
          try tour.check(spoken == [kind.spokenLabel(state: "idle")], "\(spoken)")
          let text = try renderedText(in: face)
          try tour.check(text.filter { !$0.isWhitespace }.contains("2h5minago"), text)
        }
      }
      guard mode != "night" else { continue }
      for kind in LockWidgetKind.allCases {
        if kind == .estimate {
          tour.launch(mode, extra: lockWidgetArguments(mode: mode, estimate: true))
        }
        tour.step(kind.tourStep, audit: true, flow: "widget") {
          for state in kind.states {
            for family in ["circular", "inline"] {
              let id = kind.faceID(family: family, state: state)
              let face = tour.element(id)
              try tour.require(face)
              let labels = kind.spokenLabels(in: face)
              try tour.check(labels == [kind.spokenLabel(state: state)], "\(id): \(labels)")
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
