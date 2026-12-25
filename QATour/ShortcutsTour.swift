import XCTest

extension QATourTests {
  @MainActor
  func siri() {
    step("siri-diaper", flow: "siri") {
      // Timeline steps edit the newest diaper; ask for a kind that differs from it.
      let kind = element("lastDiaper").label.hasPrefix("Diaper, wet") ? "dirty" : "wet"
      XCUIDevice.shared.siriService.activate(
        voiceRecognitionText: "Log a \(kind) diaper in Changelog")
      sleep(8)
      app.activate()
      let target = NSPredicate(format: "label BEGINSWITH %@", "Diaper, \(kind)")
      let logged = XCTNSPredicateExpectation(predicate: target, object: element("lastDiaper"))
      XCTAssertEqual(
        XCTWaiter.wait(for: [logged], timeout: 15), .completed,
        "Siri did not log the \(kind) diaper")
    }
  }
}

extension ShippedFlowsTests {
  @MainActor
  func shortcuts(_ tour: QATour) {
    let journal = UUID()
    for (id, reply, evidence) in [
      ("bottle", "Bottle saved.", "lastBottle"),
      ("start", "Feed saved.", "runningFeed"),
      ("stop", "Nursing stopped.", "lastNursing"),
      ("diaper", "Wet diaper saved.", "lastDiaper"),
      ("last-feed", "Nursing, left side, ended ", "lastNursing"),
    ] {
      tour.launch(
        "light", journal: journal,
        extra: ["-qaShortcut", id, "-bottleVolumeUnit", "milliliters"])
      tour.step("shortcut-\(id)") {
        try tour.requireProbe("reply=\(reply)")
        try tour.reveal([tour.element(evidence)])
      }
      if id == "bottle" {
        tour.step("shortcut-last-bottle") {
          for (unit, amount) in [("milliliters", "120 mL"), ("fluidOunces", "4.06 fl oz")] {
            tour.launch(
              "light", journal: journal,
              extra: ["-qaShortcut", "last-feed", "-bottleVolumeUnit", unit])
            try tour.requireProbe("reply=Last feed: bottle, \(amount),")
          }
        }
      }
    }
  }
}
