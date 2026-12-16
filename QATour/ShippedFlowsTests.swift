import UIKit
import XCTest

final class ShippedFlowsTests: XCTestCase {
  @MainActor
  func testShippedFlows() throws {
    let tour = try QATour()
    tour.launch("light", interval: 150)
    tour.step("empty-today") {
      try tour.require(tour.app.staticTexts["Nothing here yet. Your first entry starts the day."])
    }
    tour.estimate(
      "estimate-first-feed", prefix: "Next feed estimate: after the first feed")
    tour.step("empty-timeline") {
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.app.staticTexts["No entries yet."])
    }
    tour.launch("light")
    tour.estimate("estimate-off", prefix: "Next feed estimate is off")
    tour.step("two-caregiver-sync") {
      throw QATour.Gap(
        status: .notShipped, reason: "Two-caregiver sync is unchecked in PRODUCT.md.")
    }
    quickLog(tour)

    for mode in ["light", "night"] {
      tour.launch(mode)
      corrections(tour)
    }
    for mode in ["light", "ax5"] {
      tour.launch(mode, interval: 150, extra: ["-qaFailSaves", "YES"])
      retryStop(tour)
    }
    tour.estimate("estimate-around", prefix: "Next feed estimate: around ")

    tour.launch("night", night: "automatic", hour: "03")
    tour.step("automatic-night") {
      try tour.require(tour.app.navigationBars["Tonight"])
      try tour.require(tour.app.buttons["logBottle"])
      try tour.requireNightPixels()
    }
    accessibilitySettings(tour)
    shortcuts(tour)
    privacy(tour)
    try tour.finish()
  }

  @MainActor
  private func quickLog(_ tour: QATour) {
    let app = tour.app
    tour.launch("light")
    tour.step("bottle-sheet") {
      try tour.press(app.buttons["logBottle"])
      try tour.press(app.buttons["Formula"])
      try tour.press(app.buttons["amountChip120"])
      try tour.require(app.buttons["saveBottle"])
    }
    tour.step("bottle-saved") {
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved on this iPhone"))
    }
    tour.step("diaper-mixed-saved") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Mixed"])
      try tour.require(tour.banner("Mixed diaper saved on this iPhone"))
    }
    let feed = tour.element("runningFeed")
    tour.step("nursing-no-side") {
      try tour.press(app.buttons["logNursing"])
      try tour.press(app.buttons["No side"])
      try tour.require(feed)
      try tour.check(feed.label == "Nursing", "Unexpected nursing side: \(feed.label)")
    }
    tour.step("nursing-switched") {
      try tour.press(app.buttons["switchSide"])
      try tour.require(tour.labeled("Nursing, left side"))
    }
    tour.step("concurrent-timers") {
      try tour.press(app.buttons["logPump"])
      try tour.press(app.buttons["Start pumping"])
      try tour.require(tour.element("runningPump"))
      try tour.require(feed)
      try tour.require(app.buttons["stopPumping"])
      try tour.require(app.buttons["stopNursing"])
    }
    tour.step("pump-stop-amount") {
      try tour.press(app.buttons["stopPumping"])
      try tour.require(app.buttons["skipPumpAmount"])
      try tour.press(app.buttons["amountChip60"])
      try tour.press(app.buttons["addPumpAmount"])
      try tour.require(tour.banner("Pump amount saved on this iPhone"))
    }
    tour.step("past-pump") {
      try tour.press(app.buttons["logPump"])
      try tour.press(app.buttons["Log a past pump"])
      try tour.press(app.buttons["amountChip90"])
      try tour.press(app.buttons["savePump"])
      try tour.require(tour.banner("Pump saved on this iPhone"))
    }
  }

  @MainActor
  private func corrections(_ tour: QATour) {
    let app = tour.app
    let save = app.buttons["entrySave"]
    let wet = tour.row("Diaper, wet")
    let dirty = tour.row("Diaper, dirty")
    tour.step("timeline-editor") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Wet"])
      try tour.require(tour.banner("Wet diaper saved on this iPhone"))
      try tour.press(tour.tab("Timeline"))
      try tour.press(wet)
      try tour.require(save)
    }
    tour.step("timeline-edit-saved") {
      try tour.press(app.buttons["entryDiaperKind"])
      try tour.press(app.buttons["Dirty"])
      try tour.press(save)
      try tour.require(tour.banner("Changes saved on this iPhone"))
      try tour.require(dirty)
    }
    let remove = app.buttons["Remove from timeline"]
    tour.step("timeline-remove-confirmation") {
      try tour.press(dirty)
      try tour.press(app.buttons["entryDelete"])
      try tour.require(remove)
    }
    let undo = app.buttons["entryUndo"]
    tour.step("timeline-removed") {
      try tour.press(remove)
      try tour.require(tour.banner("Entry removed from Timeline"))
      try tour.require(undo)
      try tour.check(!dirty.exists, "Removed entry still in Timeline")
    }
    tour.step("timeline-restored") {
      try tour.press(undo)
      try tour.require(dirty)
    }
  }

  @MainActor
  private func retryStop(_ tour: QATour) {
    let app = tour.app
    let stop = app.buttons["stopNursing"]
    let retry = app.buttons["Retry"]
    tour.step("feed-save-failed") {
      try tour.reveal([app.buttons["logNursing"]])
      try tour.press(app.buttons["logNursing"])
      try tour.press(app.buttons["Left"])
      try tour.require(stop)
      try tour.reveal([stop])
      try tour.press(stop)
      let failure = tour.labeled("Couldn't save the feed")
      try tour.require(failure)
      try tour.reveal([failure, retry])
      if tour.mode == "ax5" {
        try tour.requireProbe("ax5=true")
      }
    }
    tour.step("feed-retry-saved") {
      try tour.press(retry)
      let saved = tour.banner("Feed saved on this iPhone")
      try tour.require(saved)
      try tour.reveal([saved])
    }
    tour.step("feed-retry-persisted") {
      tour.relaunch()
      try tour.press(tour.tab("Timeline"))
      let feed = tour.row("Nursing, left,")
      try tour.require(feed)
      try tour.check(tour.rows("Nursing").count == 1, "Expected one completed nursing entry")
      try tour.check(!stop.exists, "Nursing still running after Retry")
    }
  }

  @MainActor
  private func accessibilitySettings(_ tour: QATour) {
    for (name, menu, setting, flag) in [
      ("increase-contrast", "Display & Text Size", "Increase Contrast", "contrast=true"),
      ("reduce-motion", "Motion", "Reduce Motion", "motion=true"),
    ] {
      tour.step(name, mode: "light") {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let accessibility = settings.cells["Accessibility"]
        if !accessibility.isHittable { settings.swipeUp() }
        try tour.press(accessibility)
        try tour.press(settings.cells[menu])
        let toggle = settings.switches[setting]
        try tour.require(toggle)
        if toggle.value as? String != "1" { try tour.press(toggle) }
        try tour.check(toggle.value as? String == "1", "\(setting) did not turn on")
        // Reset before the next variant so it shows only the requested setting.
        tour.afterCapture = {
          settings.activate()
          if toggle.exists, toggle.value as? String == "1" { toggle.tap() }
          for _ in 0..<2 {
            let back = settings.navigationBars.buttons.firstMatch
            if back.exists, back.isHittable { back.tap() }
          }
          settings.terminate()
        }
        tour.launch("light")
        try tour.require(tour.app.buttons["logBottle"])
        try tour.requireProbe(flag)
      }
    }
  }

  @MainActor
  private func shortcuts(_ tour: QATour) {
    let journal = UUID()
    for (id, reply, evidence) in [
      ("bottle", "Bottle saved on this iPhone.", "lastBottle"),
      ("start", "Feed saved on this iPhone.", "runningFeed"),
      ("stop", "Nursing stopped.", "lastNursing"),
      ("diaper", "Wet diaper saved on this iPhone.", "lastDiaper"),
      ("last-feed", "Nursing, left side, ended ", "lastNursing"),
    ] {
      tour.launch("light", journal: journal, extra: ["-qaShortcut", id])
      tour.step("shortcut-\(id)") {
        try tour.requireProbe("reply=\(reply)")
        try tour.reveal([tour.element(evidence)])
      }
    }
  }

  @MainActor
  private func privacy(_ tour: QATour) {
    for id in ["privacy-today", "privacy-bottle"] {
      tour.launch("light")
      tour.step(id, capture: false) {
        try tour.require(tour.app.buttons["logBottle"])
        let target: XCUIElement
        if id == "privacy-bottle" {
          try tour.press(tour.app.buttons["logBottle"])
          target = tour.app.buttons["saveBottle"]
          try tour.require(target)
        } else {
          target = tour.app.buttons["logBottle"]
        }
        let top = tour.app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
        let down = tour.app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.9))
        top.press(forDuration: 0.1, thenDragTo: down)
        let hidden = target.waitForNonExistence(timeout: 5)
        throw QATour.Gap(
          status: .notCovered,
          reason: "\(hidden ? "Control disappeared." : "Control did not disappear.") "
            + "Notification Center obscures the inactive window. "
            + "No verifiable screenshot of the privacy cover; inspect the app switcher manually.")
      }
    }
  }
}
