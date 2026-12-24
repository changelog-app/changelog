import XCTest

extension ShippedFlowsTests {
  @MainActor
  func lockScreenWidgets(_ tour: QATour) {
    let mode = tour.appearance
    tour.launch(mode, extra: lockWidgetArguments(mode: mode))
    tour.step("widget-lock-next-feed", audit: true, flow: "widget") {
      for fixture in LockEstimateFixture.allCases {
        for suffix in ["", "-xxl"] {
          let id = LockEstimateFixture.faceID(fixture.rawValue + suffix)
          let face = tour.element(id)
          try tour.require(face)
          let labels = LockEstimateFixture.spokenLabels(in: face)
          try tour.check(labels == [fixture.spokenLabel], "\(id): \(labels)")
        }
      }
      tour.note =
        "On device, check the estimate alone and beside Care times, before Face ID. "
        + "Use light and dark wallpaper, Bold Text, and both clock formats at default and XXL. "
        + "Check clear gaps and one VoiceOver stop per rectangle. Tap to open Today. "
        + "Turn off Lock Screen Widgets under Allow Access When Locked and check for placeholders."
    }
  }
}
