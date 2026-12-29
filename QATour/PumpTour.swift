import XCTest

extension ShippedFlowsTests {
  @MainActor
  func pumpOunces(_ tour: QATour) {
    let app = tour.app
    tour.launch(tour.appearance, hour: "12")
    tour.step("pump-ounces") {
      try setPumpUnit("Milliliters", in: tour)
      tour.relaunch()
      try setPumpUnit("Fluid ounces", in: tour)
      try tour.press(app.buttons["logPump"])
      let ounces = app.buttons["Fluid ounces"]
      try tour.require(ounces)
      try tour.check(ounces.isSelected, "Pump sheet did not inherit fluid ounces")
      app.enterAmount("2", field: "pumpAmount")
      let amount = tour.element("amountValue")
      try tour.require(amount)
      try tour.check(
        amount.value as? String == "2 fluid ounces", "Unexpected pump amount: \(amount)")
      tour.preserveEvidence()
      try tour.press(app.buttons["savePump"])
      try tour.require(tour.banner("Pump saved, 2 fl oz"))
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Pump, 2 fluid ounces"))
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
