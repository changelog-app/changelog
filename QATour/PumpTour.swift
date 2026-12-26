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
      try checkPumpPresets(tour, unit: "fl oz", spokenUnit: "fluid ounces", values: [2, 3, 4])
      try tour.check(
        !app.buttons["amountChip60"].exists, "Milliliter preset shown in fluid ounces")
      try tour.press(app.buttons["amountChip2"])
      tour.preserveEvidence()
      try tour.press(app.buttons["addPumpAmount"])
      try tour.require(tour.banner("Pump amount saved"))
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Pump, 2 fluid ounces, under 1 minute"))
    }
  }

  @MainActor
  func checkPumpPresets(_ tour: QATour, unit: String, spokenUnit: String, values: [Int]) throws {
    let unitLabel = tour.app.staticTexts["pumpPresetUnit"]
    try tour.require(unitLabel)
    try tour.check(unitLabel.isHittable && unitLabel.label == unit, "Missing visible \(unit) label")
    for value in values {
      let chip = tour.app.buttons["amountChip\(value)"]
      try tour.require(chip)
      try tour.check(
        chip.label == "\(value) \(spokenUnit)", "Unexpected pump preset: \(chip.label)")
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
