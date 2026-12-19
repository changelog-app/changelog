import UIKit
import XCTest

final class ShippedFlowsTests: XCTestCase {
  @MainActor
  func testPrivacyPixelsRejectVisibleContent() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 246.0 / 255, green: 235.0 / 255, blue: 217.0 / 255, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    XCTAssertTrue(try QATour.isLightCover(XCTUnwrap(context.makeImage())))

    context.setFillColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 4, y: 4, width: 1, height: 1))
    XCTAssertFalse(try QATour.isLightCover(XCTUnwrap(context.makeImage())))
  }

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
    tour.step("widget-opens-today") {
      try widgetLinks(tour)
    }
    settings(tour)
    account(tour)
    practiceSync(tour)
    practiceStaleStop(tour)
    quickLog(tour)
    todayEnd(tour)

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
    huckleberry(tour)
    // Restore changes the shared display units; keep the milliliter scenarios ahead of it.
    backup(tour)
    try tour.finish()
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func practiceStaleStop(_ tour: QATour) {
    tour.launch(
      "light",
      extra: [
        "-syncPractice", "fake", "-qaPartnerStop", "YES", "-qaNow", "2026-01-05T03:10",
      ])
    tour.step("practice-already-stopped") {
      try tour.press(tour.app.buttons["stopNursing"])
      let banner = tour.element("alreadyStoppedBanner")
      try tour.require(banner)
      let words = banner.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      try tour.check(
        words == "Already stopped by Partner at 3:10 AM", "Unexpected banner: \(words)")
      try tour.requireProbe("announcement=\(banner.label);")
      try tour.check(banner.isHittable, "Stale-stop banner not visible")
    }
  }

  @MainActor
  private func practiceSync(_ tour: QATour) {
    tour.launch(
      "light",
      extra: [
        "-syncPractice", "fake", "-qaNow", "2026-01-05T12:00", "-bottleVolumeUnit", "milliliters",
      ])
    let rows = tour.app.descendants(matching: .any).matching(identifier: "lastDiaper")
    let partner = "by Partner. Synced."
    let local = "by you. Synced."
    tour.step("practice-today") {
      let diaper = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", partner)).firstMatch
      try tour.require(diaper)
      try tour.reveal([diaper])
    }
    tour.step("practice-save") {
      try tour.press(tour.app.buttons["logDiaper"])
      try tour.press(tour.app.buttons["Mixed"])
      try tour.require(tour.banner("Mixed diaper saved on this iPhone"))
      try tour.require(rows.matching(NSPredicate(format: "label CONTAINS[c] %@", local)).firstMatch)
    }
    tour.step("practice-timeline") {
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.element("syncSummary"))
      for (title, metadata) in [
        ("Diaper, mixed", local), ("Bottle, 120 milliliters, formula", partner),
      ] {
        let row = tour.rows(title).matching(NSPredicate(format: "value CONTAINS[c] %@", metadata))
          .firstMatch
        try tour.require(row)
      }
    }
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
      try tour.press(app.buttons["settings"])
      try tour.pressSettingsAction("bottleVolumeUnit")
      try tour.press(app.buttons["Fluid ounces"])
      try tour.press(app.buttons["settingsDone"])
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
      for value in [2, 3, 4] {
        let chip = app.buttons["amountChip\(value)"]
        try tour.require(chip)
        try tour.check(
          chip.label == "\(value) fluid ounces", "Unexpected pump preset: \(chip.label)")
      }
      try tour.check(!app.buttons["amountChip60"].exists, "Milliliter preset shown in fluid ounces")
      try tour.press(app.buttons["amountChip3"])
      let amount = tour.element("amountValue")
      try tour.check(amount.value as? String == "3 fluid ounces", "Unexpected selected pump amount")
      tour.preserveEvidence()
      try tour.press(app.buttons["addPumpAmount"])
      try tour.require(tour.banner("Pump amount saved on this iPhone"))
    }
    tour.step("past-pump") {
      try tour.press(app.buttons["logPump"])
      try tour.press(app.buttons["Log a past pump"])
      try tour.press(app.buttons["Milliliters"])
      try tour.press(app.buttons["amountChip90"])
      try tour.press(app.buttons["savePump"])
      try tour.require(tour.banner("Pump saved on this iPhone"))
    }
  }

  @MainActor
  private func todayEnd(_ tour: QATour) {
    let journal = UUID()
    let app = tour.app
    for mode in ["light", "night"] {
      tour.launch(mode, journal: journal, interval: 150, hour: "12")
      tour.step("today-end") {
        let bottle = app.buttons["logBottle"]
        try tour.require(bottle)
        let stop = app.buttons["stopNursing"]
        if mode == "light", !stop.exists {
          try tour.press(app.buttons["logNursing"])
          try tour.press(app.buttons["Left"])
          try tour.require(stop)
        }
        if stop.exists {
          try tour.press(stop)
          let saved = tour.banner("Feed saved on this iPhone")
          try tour.require(saved)
          try tour.check(saved.waitForNonExistence(timeout: 12), "Feed banner still visible.")
        }
        let estimate = tour.element("nextFeedEstimate")
        try tour.require(estimate)
        try tour.check(estimate.label.hasPrefix("Next feed estimate: around "), "No finished feed.")
        try assertTodayBottom(tour, estimate: estimate, bottle: bottle)
        let version = app.staticTexts
          .matching(NSPredicate(format: "label BEGINSWITH %@", "Version "))
        try tour.check(!version.firstMatch.exists, "Today must not show the app version.")
      }
    }
  }

  @MainActor
  private func assertTodayBottom(
    _ tour: QATour, estimate: XCUIElement, bottle: XCUIElement
  ) throws {
    let app = tour.app
    let scroll = app.scrollViews.firstMatch
    try tour.require(scroll)
    let viewport = scroll.frame.intersection(app.frame)
    let top = max(viewport.minY, app.navigationBars.firstMatch.frame.maxY)
    let bottom = min(viewport.maxY, bottle.frame.minY)
    try tour.check(bottom > top, "No scrollable area above the log buttons.")
    let visible = CGRect(x: viewport.minX, y: top, width: viewport.width, height: bottom - top)
    let origin = scroll.coordinate(withNormalizedOffset: .zero)
    let start = origin.withOffset(
      CGVector(
        dx: visible.midX - scroll.frame.minX,
        dy: visible.minY + 0.8 * visible.height - scroll.frame.minY))
    let end = start.withOffset(CGVector(dx: 0, dy: -0.6 * visible.height))
    for _ in 0..<8 {
      let before = estimate.frame
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
      let after = estimate.frame
      if !after.isEmpty, abs(after.minY - before.minY) < 1 {
        try tour.check(
          visible.contains(after) && estimate.isHittable,
          "Estimate not fully visible above the log buttons at the bottom of Today.")
        return
      }
    }
    try tour.check(false, "Could not reach the bottom of Today.")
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
    let retry = app.buttons["Retry saving the feed"]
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
      // The banner sits in a pinned slot outside the scroll view, like every other saved banner the tour
      // requires. Scrolling to "reveal" it never succeeded and outlived its 4-8 s life (main run 49810863355).
      try tour.require(tour.banner("Feed saved on this iPhone"))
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
        let bottle = tour.app.buttons["logBottle"]
        try tour.press(bottle)
        try tour.press(tour.app.buttons["Formula"])
        try tour.press(tour.app.buttons["amountChip120"])
        let save = tour.app.buttons["saveBottle"]
        if id == "privacy-bottle" {
          try tour.require(save)
        } else {
          try tour.press(save)
          try tour.require(tour.banner("Bottle saved on this iPhone"))
        }
        try tour.checkInactiveCover()
      }
    }
  }
}
