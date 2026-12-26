import XCTest
import notify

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
    tour.launch(
      tour.appearance, interval: nil,
      extra: automaticEstimateArguments + [
        "-qaDayLineFixture", "YES", "-qaNow", "2025-12-14T14:41",
      ])
    tour.step("settings-automatic", flow: "settings") {
      try checkAutomaticSetting(tour)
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
    tour.step("estimate-details-learned", flow: "estimate") {
      try openEstimateDetails(tour)
      try tour.require(tour.element("estimateGapStrip"))
    }
    tour.step("timeline-estimate-backdated", flow: "timeline") {
      try closeEstimateDetails(tour)
      try tour.press(tour.tab("Timeline"))
      try removeFeed(start: "10:05", tour: tour)
      try checkDayLine(time: "3:36 PM", tour: tour)
    }
    tour.step("estimate-learning", flow: "estimate") {
      try checkToday(
        time: "3:36 PM", footnote: "Using 3 hours as a fallback.",
        visibleDuration: "3h", tour: tour)
    }
    estimateDetailsFallbacks(tour)
    stableEstimateDetails(tour)
    midnightEstimate(tour)
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func midnightEstimate(_ tour: QATour) {
    tour.launch(
      tour.appearance, interval: 180,
      extra: ["-qaEstimateFixture", "midnight", "-qaNow", "2026-12-15T00:30"])
    tour.step("estimate-after-midnight", flow: "estimate") {
      try checkToday(time: "2:30 AM", footnote: "from your setting.", tour: tour)
    }
    tour.step("estimate-details-midnight", flow: "estimate") {
      try openEstimateDetails(tour)
      let hero = tour.app.staticTexts
        .matching(NSPredicate(format: "label BEGINSWITH 'Around '")).firstMatch
      try tour.require(hero)
      let label = hero.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      try tour.check(label == "Around 2:30 AM", label)
      let start = tour.app.staticTexts
        .matching(NSPredicate(format: "label BEGINSWITH 'The last feed started'")).firstMatch
      try tour.require(start)
      let spoken = start.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      try tour.check(spoken == "The last feed started on December 14 at 11:30 PM.", spoken)
      try tour.require(tour.app.buttons["estimateSettings"])
    }
  }

  @MainActor
  private func stableEstimateDetails(_ tour: QATour) {
    let app = tour.app
    tour.launch(
      tour.appearance, interval: nil,
      extra: automaticEstimateArguments + [
        "-qaEstimateFixture", "merged", "-qaNow", "2026-12-15T13:10",
        "-qaEstimatePrivacy", "YES", "-qaTestDynamicType", "YES",
      ])
    tour.step("estimate-details-merged", flow: "estimate") {
      try openEstimateDetails(tour)
      let first = app.staticTexts.matching(
        NSPredicate(format: "label ENDSWITH 'counted as one feed.'")
      ).firstMatch
      try tour.require(first)
      try tour.check(first.label.hasPrefix("The typical gap was"), first.label)
      let second = app.staticTexts.matching(
        NSPredicate(format: "label CONTAINS 'median twice'")
      ).firstMatch
      try tour.require(second)
    }
    tour.step("estimate-details-stable", flow: "estimate") {
      let nav = app.navigationBars["Next feed estimate"]
      let list = app.staticTexts["Oldest to newest · 48 hours"]
      notify_post("com.kivarsha.changelog.qa-text-size.accessibility1")
      try tour.require(list)
      notify_post("com.kivarsha.changelog.qa-estimate-scene.inactive")
      try tour.check(nav.waitForNonExistence(timeout: 10), "Estimate visible while inactive")
      try tour.check(!list.exists, "Estimate gaps visible while inactive")
      notify_post("com.kivarsha.changelog.qa-estimate-scene.active")
      try tour.require(nav)
      try tour.require(list)
    }
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func checkAutomaticSetting(_ tour: QATour) throws {
    let app = tour.app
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

  @MainActor
  func openEstimateDetails(_ tour: QATour) throws {
    let card = tour.app.buttons["nextFeedEstimate"]
    try tour.reveal([card], clearingLogTray: true)
    try tour.press(card)
    try tour.require(tour.app.navigationBars["Next feed estimate"])
  }

  @MainActor
  func firstFeedEstimateDetails(_ tour: QATour) {
    tour.step("estimate-first-feed", flow: "estimate") {
      try openEstimateDetails(tour)
      try tour.require(tour.app.staticTexts["There’s no feed start to count from yet."])
      tour.preserveEvidence(audit: false)
      try closeEstimateDetails(tour)
    }
  }

  @MainActor
  private func closeEstimateDetails(_ tour: QATour) throws {
    let navigation = tour.app.navigationBars["Next feed estimate"]
    try tour.press(navigation.buttons["Close"])
    try tour.check(navigation.waitForNonExistence(timeout: 10), "Details did not close")
  }

  @MainActor
  private func estimateDetailsFallbacks(_ tour: QATour) {
    let app = tour.app
    estimateFallbackTrays(tour)
    if tour.appearance == "dark" {
      tour.launch(
        "dark", interval: nil,
        extra: automaticEstimateArguments + [
          "-qaEstimateFixture", "learned", "-qaNow", "2026-12-15T13:10",
        ])
      tour.step("estimate-details-overall", flow: "estimate") {
        try openEstimateDetails(tour)
        try tour.require(
          app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Only 2 gaps'")).firstMatch
        )
      }

      return
    }
    tour.launch(
      "light", interval: 150,
      extra: [
        "-qaEstimateFixture", "fixed", "-qaNow", "2026-12-15T13:10", "-qaEstimateNursing", "YES",
        "-qaInAppTimersOnly",
      ])
    tour.step("estimate-details-fixed", flow: "estimate") {
      try openEstimateDetails(tour)
      let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Around 3:40'"))
      try tour.require(result.firstMatch)
    }
    tour.step("estimate-details-settings", flow: "estimate") {
      try tour.press(app.buttons["estimateSettings"])
      try tour.require(app.navigationBars["Settings"])
      try tour.check(app.switches["estimateEnabled"].isHittable, "Estimate setting not in view")
    }
    tour.step("estimate-details-running", flow: "estimate") {
      try tour.press(app.buttons["settingsDone"])
      try openEstimateDetails(tour)
      notify_post("com.kivarsha.changelog.qa-estimate-nursing")
      try tour.require(app.buttons["stopNursing"])
      try tour.check(!app.navigationBars["Next feed estimate"].exists, "Details during nursing")
      try tour.check(!app.buttons["nextFeedEstimate"].exists, "Estimate during nursing")
    }
  }

  @MainActor
  private func estimateFallbackTrays(_ tour: QATour) {
    let app = tour.app
    for mode in tour.modesIncludingAX5 {
      let time = mode == "ax5" ? "02:41" : "14:41"
      tour.launch(
        mode, interval: nil,
        extra: [
          "-nextFeedEstimateMode", "automatic", "-nextFeedIntervalMinutes", "150",
          "-nextFeedLastFixedMinutes", "150", "-nextFeedPickedFixedInterval", "YES",
          "-qaEstimateFixture", "sparse",
          "-qaNow", "2026-12-15T\(time)",
        ])
      tour.step("estimate-details-sparse", flow: "estimate") {
        try openEstimateDetails(tour)
        try tour.require(app.staticTexts["4 feeds in 48 hours"])
        try tour.require(app.staticTexts[mode == "ax5" ? "Feed starts" : "Feed starts today"])
        let starts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Feed start,'"))
        try tour.check(starts.count == 4, "Expected four counted starts")
        if mode == "ax5" {
          let labels = starts.allElementsBoundByIndex.map {
            $0.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
          }
          try tour.check(
            labels == [
              "Feed start, December 14 at 6:00 PM", "Feed start, December 14 at 8:25 PM",
              "Feed start, December 14 at 11:00 PM", "Feed start, 2:41 AM",
            ], "Incorrect spoken start labels across midnight: \(labels)")
        }
      }

      guard mode != "ax5" else { continue }
      let lastFixed = mode == "dark"
      tour.launch(
        mode, interval: nil,
        extra: (lastFixed
          ? automaticEstimateArguments + ["-nextFeedPickedFixedInterval", "YES"] : [])
          + ["-qaEstimateFixture", "long", "-qaNow", "2026-12-15T14:41"])
      tour.step("estimate-details-long", flow: "estimate") {
        try openEstimateDetails(tour)
        let title = lastFixed ? "Why 3 hours?" : "Why the default 3 hours?"
        try tour.require(app.staticTexts[title])
        let source = lastFixed ? "your last fixed interval of 3 hours" : "the default 3 hours"
        let fallback = """
          With fewer than 10 feeds, Automatic adds \(source) to the latest feed start.
          """
        try tour.require(app.staticTexts[fallback])
        try tour.check(!tour.element("estimateGapStrip").exists, "Fallback has a learned chart")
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
      try tour.check(text.filter { !$0.isWhitespace }.contains("Using\(visibleDuration)as"), text)
    }
    if tour.mode == "dark" { try tour.requireDarkPixels() }
  }
}
