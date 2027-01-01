import XCTest

extension QATour {
  func timelineUndo() {
    let undo = app.buttons["entryUndo"]
    for mode in modesIncludingAX5 {
      launchUndoFixture(mode)
      step("timeline-undo-clear", flow: "timeline") {
        if mode == "ax5" { try requireProbe("ax5=true") }
        try deleteForUndoCapture()
        let removal = app.staticTexts.matching(identifier: "savedBanner")
          .matching(NSPredicate(format: "label == %@", "Entry removed from Timeline"))
        try check(removal.count == 1, "Expected exactly one removal banner")
        try press(undo)
        let banner = element("entryUndoFailure")
        let failures = app.scrollViews["failedSaves"]
        let retry = app.buttons["failureRetry"]
        try require(banner)
        try check(
          banner.label.contains("Unlock your iPhone once, then try again."),
          "The warning does not say why: \(banner.label)")
        let last = app.buttons.matching(identifier: "timelineRow")
          .matching(NSPredicate(format: "label BEGINSWITH %@", "Nursing, left")).firstMatch
        let scroll = app.timelineList
        for _ in 0..<12 where !last.isHittable || last.frame.maxY > app.dockTop {
          scroll.swipeUp()
        }
        try check(last.isHittable, "Last row cannot be reached")
        try check(last.frame.minY >= failures.frame.maxY, "The warning covers the last row")
        try check(last.frame.maxY <= app.dockTop, "The bar covers the last row")
        try check(banner.isHittable && retry.isHittable, "Undo failure feedback is offscreen")
        try check(!undo.exists, "A failed Undo warns a second time")
        try check(!removal.firstMatch.exists, "Failed Undo still shows its removal confirmation")
        if mode != "ax5" {
          preserveEvidence(audit: false)
          try press(app.buttons["stopNursing"])
          try require(self.banner("Feed saved"))
          let undoStop = app.buttons["bannerUndo"]
          try require(undoStop)
          try check(undoStop.isEnabled && undoStop.isHittable, "Feed Stop Undo is not actionable")
          try check(banner.isHittable && retry.isHittable, "Save hid the failed removal Undo")
        }
      }
    }
  }

  private func launchUndoFixture(_ mode: String) {
    launch(
      mode,
      extra: [
        "-qaDayLineFixture", "YES", "-qaNow", "2025-12-15T03:12",
        "-qaHoldRemovalUndo", "YES",
        "-qaFailRemovalUndo", "YES",
      ])
  }

  private func deleteForUndoCapture() throws {
    app.showEntries()
    let row = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, wet")).firstMatch
    let scroll = app.timelineList
    for _ in 0..<8 where !row.isHittable { scroll.swipeUp() }
    try press(row)
    try press(app.buttons["entryDelete"])
    try require(app.buttons["entryUndo"])
  }
}
