import XCTest

extension ShippedFlowsTests {
  @MainActor
  func pumpStopOunces(_ tour: QATour) {
    let app = tour.app
    tour.launch(tour.appearance, hour: "12", extra: ["-qaRadialClock", "YES"])
    tour.step("pump-stop-ounces") {
      try setPumpUnit("Milliliters", in: tour)
      tour.relaunch()
      try setPumpUnit("Fluid ounces", in: tour)
      try tour.press(app.buttons["logPump"])
      try tour.press(app.buttons["Start pumping"])
      try tour.press(app.buttons["stopPumping"])
      try tour.require(app.buttons["skipPumpAmount"])
      let stopNote = tour.labeled("Pump saved, under 1 minute")
      try tour.require(stopNote)
      let text = try renderedText(in: stopNote)
      try tour.check(text.contains("Pump saved, under 1 min"), text)
      let ounces = app.buttons["Fluid ounces"]
      try tour.require(ounces)
      try tour.check(ounces.isSelected, "Pump sheet did not inherit fluid ounces")
      app.enterAmount("2", field: "pumpAmount")
      let amount = tour.element("amountValue")
      try tour.require(amount)
      try tour.check(
        amount.value as? String == "2 fluid ounces", "Unexpected pump amount: \(amount)")
      tour.preserveEvidence()
      try tour.press(app.buttons["addPumpAmount"])
      try tour.require(tour.banner("Pump amount saved"))
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Pump, 2 fluid ounces, under 1 minute"))
    }
  }

  @MainActor
  private func setPumpUnit(_ unit: String, in tour: QATour) throws {
    try tour.press(tour.app.buttons["settings"])
    let option = tour.app.buttons[unit]
    let scroll = tour.app.scrollViews["settingsScroll"]
    for _ in 0..<4 where !option.isHittable { scroll.swipeUp() }
    try tour.press(option)
    try tour.check(option.isSelected, "Bottle volume option did not stay selected")
    try tour.press(tour.app.buttons["settingsDone"])
  }
}
