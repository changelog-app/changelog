import XCTest

extension ShippedFlowsTests {
  @MainActor
  func privacy(_ tour: QATour) {
    for id in ["privacy-today", "privacy-bottle"] {
      tour.launch("light")
      tour.step(id, capture: false) {
        let bottle = tour.app.buttons["logBottle"]
        try tour.press(bottle)
        try tour.press(tour.app.buttons["Formula"])
        try tour.press(tour.app.buttons["amountChip120"])
        let save = tour.app.buttons["saveBottle"]
        if id == "privacy-bottle" {
          try tour.require(save)
        } else {
          try tour.press(save)
          try tour.require(tour.banner("Bottle saved"))
        }
        try tour.checkInactiveCover()
      }
    }
  }
}
