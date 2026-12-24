import XCTest

extension ShippedFlowsTests {
  @MainActor
  func lockScreenWidgets(_ tour: QATour) {
    let mode = tour.appearance
    tour.launch(mode, extra: lockWidgetArguments(mode: mode))
    tour.step("widget-lock-next-feed", audit: true, flow: "widget") {
      for fixture in LockEstimateFixture.allCases {
        let id = LockEstimateFixture.faceID(fixture.rawValue)
        let face = tour.element(id)
        try tour.require(face)
        let labels = LockEstimateFixture.spokenLabels(in: face)
        try tour.check(labels == [fixture.spokenLabel], "\(id): \(labels)")
      }
      tour.note =
        "On device, check both rectangles before Face ID. Tap to open Today. "
        + "Turn off Lock Screen Widgets under Allow Access When Locked and check for placeholders."
    }
  }
}
