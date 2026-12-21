import XCTest

extension ShippedFlowsTests {
  @MainActor
  func lockScreenWidgets(_ tour: QATour) {
    for mode in ["light", "dark"] {
      tour.launch(mode, extra: lockWidgetArguments(mode: mode))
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
