import XCTest

extension ShippedFlowsTests {
  var automaticEstimateArguments: [String] {
    [
      "-nextFeedEstimateMode", "automatic", "-nextFeedIntervalMinutes", "180",
      "-nextFeedLastFixedMinutes", "180",
    ]
  }

  @MainActor
  func automaticEstimate(_ tour: QATour) {
    let app = tour.app
    for mode in ["light", "night"] {
      tour.launch(
        mode, interval: nil,
        extra: automaticEstimateArguments + [
          "-qaDayLineFixture", "YES", "-qaNow", "2025-12-14T14:41",
        ])
      tour.step("settings-automatic", flow: "settings") {
        try tour.press(app.buttons["settings"])
        let picker = app.buttons["feedInterval"]
        try tour.require(picker)
        try tour.check(
          picker.value as? String
            == "Automatic. Estimates the next feed from the last 48 hours of feed logs.",
          "Expected Automatic interval and its explanation")
        let scroll = app.scrollViews["settingsScroll"]
        for _ in 0..<4 where !picker.isHittable || !scroll.frame.contains(picker.frame) {
          let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
          let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
          start.press(
            forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        try tour.check(picker.isHittable, "Interval menu is not visible")
      }
      tour.step("timeline-estimate-learned", flow: "timeline") {
        try tour.press(app.buttons["settingsDone"])
        try tour.require(app.buttons["stopNursing"])
        try tour.check(!tour.element("nextFeedEstimate").exists, "Estimate during nursing")
        try tour.press(tour.tab("Timeline"))
        try removeFeed(start: "Started 2:29", tour: tour)
        // Six starts through 12:36. Median gap 165 min, daytime median 151 min.
        try checkDayLine(time: "3:11 PM", tour: tour)
      }
      tour.step("estimate-learned", flow: "estimate") {
        try checkToday(time: "3:11 PM", footnote: "Based on recent feeds.", tour: tour)
      }
      tour.step("timeline-estimate-backdated", flow: "timeline") {
        try tour.press(tour.tab("Timeline"))
        try removeFeed(start: "10:05", tour: tour)
        try checkDayLine(time: "3:36 PM", tour: tour)
      }
      tour.step("estimate-learning", flow: "estimate") {
        try checkToday(
          time: "3:36 PM", footnote: "Using 3 hours until there are enough feeds.",
          visibleDuration: "3h", tour: tour)
      }
    }
  }

  @MainActor
  private func removeFeed(start: String, tour: QATour) throws {
    let app = tour.app
    let row = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "value CONTAINS %@", start)).firstMatch
    try tour.reveal([row])
    try tour.press(row)
    let delete = app.buttons["entryDelete"]
    for _ in 0..<3 where !delete.isHittable { app.swipeUp() }
    try tour.press(delete)
    try tour.press(app.buttons["Remove from timeline"])
    try tour.require(app.navigationBars["Timeline"])
    try tour.check(row.waitForNonExistence(timeout: 10), "Feed still present at \(start)")
  }

  @MainActor
  private func checkDayLine(time: String, tour: QATour) throws {
    let line = tour.element("timelineDayLine")
    try tour.reveal([line])
    let spoken = (line.value as? String ?? "").split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    try tour.check(spoken.contains("Last feed 12:36 PM."), spoken)
    try tour.check(spoken.contains("Next feed estimate: around \(time)."), spoken)
  }

  @MainActor
  private func checkToday(
    time: String, footnote: String, visibleDuration: String? = nil, tour: QATour
  ) throws {
    try tour.press(tour.tab("Today"))
    let card = tour.element("nextFeedEstimate")
    try tour.require(card)
    try tour.reveal([card], clearingLogTray: true)
    let spoken = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    try tour.check(spoken.hasPrefix("Next feed estimate: around \(time)"), spoken)
    try tour.check(spoken.contains(footnote), spoken)
    if let visibleDuration {
      let text = try renderedText(in: card)
      try tour.check(text.filter { !$0.isWhitespace }.contains("Using\(visibleDuration)until"), text)
    }
    if tour.mode == "night" { try tour.requireNightPixels() }
  }
}
