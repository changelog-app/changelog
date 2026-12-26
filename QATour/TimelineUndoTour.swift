import XCTest

extension QATour {
  func timelineUndo() {
    let undo = app.buttons["entryUndo"]
    for mode in modesIncludingAX5 {
      launchUndoFixture(mode, hold: true)
      step("timeline-undo-clear", flow: "timeline") {
        if mode == "ax5" { try requireProbe("ax5=true") }
        try deleteForUndoCapture()
        let removal = app.staticTexts.matching(identifier: "savedBanner")
          .matching(NSPredicate(format: "label == %@", "Entry removed from Timeline"))
        try check(removal.count == 1, "Expected exactly one removal banner")
        try press(undo)
        let banner = element("entryUndoFailure")
        let reason = app.staticTexts["Unlock your iPhone once, then try again."]
        try require(banner)
        try require(reason)
        let last = app.buttons.matching(identifier: "timelineRow")
          .matching(NSPredicate(format: "label BEGINSWITH %@", "Nursing, left")).firstMatch
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<12 where !last.isHittable || last.frame.maxY > banner.frame.minY {
          scroll.swipeUp()
        }
        try check(last.isHittable, "Last row cannot be reached")
        try check(last.frame.minY >= app.navigationBars["Timeline"].frame.maxY, "Row top clipped")
        try check(last.frame.maxY <= banner.frame.minY, "Feedback covers the last row")
        try check(banner.isHittable && reason.isHittable, "Undo failure feedback is offscreen")
        try check(undo.isHittable, "Undo is no longer visible")
        try check(!removal.firstMatch.exists, "Failed Undo still shows its removal confirmation")
        if mode != "ax5" {
          preserveEvidence(audit: false)
          try press(app.buttons["stopNursing"])
          try require(self.banner("Feed saved"))
          let undoStop = app.buttons["undoStop"]
          try require(undoStop)
          try check(undoStop.isEnabled && undoStop.isHittable, "Feed Stop Undo is not actionable")
          try check(undo.isHittable && reason.isHittable, "Save hid the failed removal Undo")
        }
      }
    }
    launchUndoFixture(appearance, hold: false)
    step("timeline-undo-expired", flow: "timeline") {
      try deleteForUndoCapture()
      try check(!undo.waitForNonExistence(timeout: 2), "Undo disappeared too early")
      try check(undo.waitForNonExistence(timeout: 12), "Undo did not expire")
    }
  }

  private func launchUndoFixture(_ mode: String, hold: Bool) {
    launch(
      mode,
      extra: [
        "-qaDayLineFixture", "YES", "-qaNow", "2025-12-15T03:12",
        "-qaHoldRemovalUndo", hold ? "YES" : "NO",
        "-qaFailRemovalUndo", hold ? "YES" : "NO",
      ])
  }

  private func deleteForUndoCapture() throws {
    try press(tab("Timeline"))
    let row = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, wet")).firstMatch
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<8 where !row.isHittable { scroll.swipeUp() }
    try press(row)
    try press(app.buttons["entryDelete"])
    try press(app.buttons["Remove from timeline"])
    try require(app.buttons["entryUndo"])
  }
}
