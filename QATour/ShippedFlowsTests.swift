import UIKit
import XCTest

final class ShippedFlowsTests: XCTestCase {
  @MainActor
  func testShippedFlows() throws {
    let tour = try QATour()
    if tour.appearance == "dark" {
      practiceWidgetFaces(tour)
      redactedWidgetFaces(tour)
      customize(tour)
      sharedFlows(tour)
      pumpOunces(tour)
      return try tour.finish()
    }
    tour.launch("light", interval: nil, extra: automaticEstimateArguments)
    tour.step("empty-today") {
      try tour.require(tour.app.staticTexts["Nothing here yet. Your first entry starts the day."])
    }
    firstFeedEstimateDetails(tour)
    tour.step("widget-opens-today") {
      try widgetLinks(tour)
    }
    practiceWidgetFaces(tour)
    widgetDayLine(tour)
    quickLogWidget(tour)
    redactedWidgetFaces(tour)
    settings(tour)
    sharedFlows(tour)
    tour.assertQuickLogReachable("quick-log-reach")

    for mode in ["light", "ax5"] {
      tour.launch(mode, interval: 150, extra: ["-qaFailSaves", "YES"])
      retryStop(tour)
    }
    tour.estimate("estimate-around", prefix: "Next feed estimate: around ")

    tour.launch("light", automaticAppearance: true, hour: "03")
    tour.step("automatic-dark") {
      try tour.require(tour.app.navigationBars["Tonight"])
      try tour.require(tour.app.buttons["logBottle"])
      try tour.requireDarkPixels()
    }
    accessibilitySettings(tour)
    shortcuts(tour)
    huckleberry(tour)
    // Restore changes the shared display units; both later tours set their own baseline.
    backup(tour)
    widgetLatestFeed(tour)
    pumpOunces(tour)
    try tour.finish()
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func sharedFlows(_ tour: QATour) {
    automaticEstimate(tour)
    account(tour)
    if tour.appearance == "light" {
      practiceSync(tour)
      practiceStaleStop(tour)
      quickLog(tour)
    }
    radialQuickLog(tour)
    todayEnd(tour)
    tour.launch(
      tour.appearance,
      extra: [
        "-qaNewerFixture", "empty", "-qaNow", "2026-01-05T12:00", "-qaCaregivers", "owner",
        "--fake-account-signed-in", "-qaHoldRemovalUndo", "YES",
      ])
    corrections(tour)
    newerEntries(tour)
    tour.timelineUndo()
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
    let partner = "by Partner"
    let local = "by you"
    tour.step("practice-today") {
      let diaper = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", partner)).firstMatch
      try tour.require(diaper)
      try tour.reveal([diaper])
      try tour.check(!diaper.label.contains("Synced"), "Healthy Today card exposes sync status")
      try tour.check(!tour.element("offlineSync").exists, "Healthy Today shows an offline icon")
    }
    tour.step("practice-save") {
      try tour.press(tour.app.buttons["logDiaper"])
      try tour.press(tour.app.buttons["Mixed"])
      try tour.require(tour.banner("Mixed diaper saved"))
      try tour.require(rows.matching(NSPredicate(format: "label CONTAINS[c] %@", local)).firstMatch)
    }
    tour.step("practice-timeline") {
      tour.app.showEntries()
      try tour.check(!tour.element("offlineSync").exists, "Healthy Today shows an offline icon")
      for (title, metadata) in [
        ("Diaper, mixed", local), ("Bottle, 120 milliliters, formula", partner),
      ] {
        let row = tour.rows(title).matching(NSPredicate(format: "value CONTAINS[c] %@", metadata))
          .firstMatch
        try tour.require(row)
        let value = row.value as? String ?? ""
        try tour.check(
          !value.contains("Synced") && !value.contains("Not synced yet"),
          "Healthy row exposes sync status")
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
      app.enterAmount("120")
      try tour.require(app.buttons["saveBottle"])
    }
    tour.step("bottle-saved") {
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved"))
    }
    tour.step("diaper-mixed-saved") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Mixed"])
      try tour.require(tour.banner("Mixed diaper saved"))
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
    tour.step("pump-saved") {
      try tour.press(app.buttons["logPump"])
      app.enterAmount("90", field: "pumpAmount")
      try tour.press(app.buttons["savePump"])
      try tour.require(tour.banner("Pump saved"))
    }
  }

  @MainActor
  private func todayEnd(_ tour: QATour) {
    let journal = UUID()
    let app = tour.app
    tour.launch(tour.appearance, journal: journal, interval: 150, hour: "12")
    tour.step("today-end") {
      let bottle = app.buttons["logBottle"]
      try tour.require(bottle)
      let stop = app.buttons["stopNursing"]
      if !stop.exists {
        try tour.press(app.buttons["logNursing"])
        try tour.press(app.buttons["Left"])
        try tour.require(stop)
      }
      if stop.exists {
        try tour.press(stop)
        let saved = tour.banner("Feed saved")
        try tour.require(saved)
        try tour.check(saved.waitForNonExistence(timeout: 12), "Feed banner still visible.")
      }
      let estimate = tour.element("nextFeedEstimate")
      try tour.require(estimate)
      try tour.check(estimate.label.hasPrefix("Next feed estimate: around "), "No finished feed.")
      try tour.reveal([estimate, bottle])
      let version = app.staticTexts
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Version "))
      try tour.check(!version.firstMatch.exists, "Today must not show the app version.")
    }
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func corrections(_ tour: QATour) {
    let app = tour.app
    let save = app.buttons["entrySave"]
    let wet = tour.row("Diaper, wet")
    let dirty = tour.row("Diaper, dirty")
    tour.step("timeline-editor") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Wet"])
      try tour.require(tour.banner("Wet diaper saved"))
      tour.app.showEntries()
      try requireNewerNotice(tour)
      try tour.press(wet)
      try tour.require(save)
    }
    tour.step("timeline-edit-saved") {
      try tour.press(app.buttons["entryDiaperKind"])
      try tour.press(app.buttons["Dirty"])
      try tour.press(save)
      try tour.require(tour.banner("Changes saved"))
      try tour.require(dirty)
      try requireNewerNotice(tour)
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
      try tour.check(!dirty.exists, "Removed entry still in the log")
      try requireNewerNotice(tour)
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
      if tour.mode == "ax5" {
        try tour.requireProbe("ax5=true")
        let discard = tour.app.buttons["Discard the feed"]
        try tour.require(discard)
        try tour.check(
          failure.isHittable && retry.isHittable && discard.isHittable,
          "Failure and recovery actions must be visible without scrolling")
      } else {
        try tour.reveal([failure, retry])
      }
    }
    tour.step("feed-retry-saved") {
      try tour.press(retry)
      // The banner sits in a pinned slot outside the scroll view, like every other saved banner the tour
      // requires. Scrolling to "reveal" it never succeeded and outlived its 4-8 s life (main run 49810863355).
      try tour.require(tour.banner("Feed saved"))
    }
    tour.step("feed-retry-persisted") {
      tour.relaunch()
      tour.app.showEntries()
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

}
