import UIKit
import XCTest

final class TabTitlesTour: XCTestCase {
  private static let journal = UUID(uuidString: "00000000-0000-4000-8000-000000000346")!
  private static let flow = "tab-titles"
  private static let voiceOver =
    "Manual VoiceOver: open this tab and confirm the page is named, with its tab spoken as selected."

  private enum Tab: String, CaseIterable {
    case today = "Today"
    case trends = "Trends"

    var bar: [String] {
      ["todayTab", "trendsTab", "settings", self == .today ? "logAnything" : "addMeasurement"]
    }
  }

  @MainActor
  func testEvidence() throws {
    let tour = try QATour()
    let before = ProcessInfo.processInfo.environment["QA_TOUR_TAB_TITLES_CAPTURE_ONLY"] == "1"
    tour.launch(tour.appearance, journal: Self.journal, hour: "12")
    for tab in Tab.allCases {
      tour.step("tab-title-\(tab.rawValue.lowercased())", audit: true, flow: Self.flow) {
        tour.note = (before ? "Base capture; inline checks disabled. " : "") + Self.voiceOver
        if tab == .today && !before {
          try tour.require(tour.tab(tab.rawValue))
          let labels = tab.bar.prefix(3).map { tour.app.buttons[$0].label }
          try tour.check(labels == ["Today", "Trends", "Settings"], "Unexpected tabs: \(labels)")
        }
        try select(tab, in: tour)
        try assertTitle(tab.rawValue, on: tab, in: tour, before: before)
      }
    }
    guard tour.appearance == "light" else { return try tour.finish() }
    tour.launch("ax5", journal: Self.journal, hour: "12")
    tour.step("tab-title-today", audit: true, flow: Self.flow) {
      let width = tour.app.frame.width
      let fit = width <= 375 ? "" : "Smallest available simulator; ≤375 pt not verified. "
      tour.note =
        (before ? "Base capture; inline checks disabled. " : "")
        + "AX5 at \(Int(width)) pt. \(fit)" + Self.voiceOver
      var todayFailure: (any Error)?
      do {
        try assertAX5(tour)
        try assertTitle("Today", on: .today, in: tour, before: before)
      } catch {
        todayFailure = error
      }
      tour.preserveEvidence()
      tour.launch("ax5", journal: Self.journal, hour: "03")
      defer { attachTonight(tour) }
      try assertAX5(tour)
      try assertTitle("Tonight", on: .today, in: tour, before: before)
      if let todayFailure { throw todayFailure }
    }
    if !before { tour.assertQuickLogReachable("quick-log-reach-compact") }
    try tour.finish()
  }

  @MainActor
  private func attachTonight(_ tour: QATour) {
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = "AX5 Tonight (companion to the Today manifest screenshot)"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let audit = XCTAttachment(string: tour.accessibilityAudit().joined(separator: "\n"))
    audit.name = "AX5 Tonight accessibility audit"
    audit.lifetime = .keepAlways
    add(audit)
  }

  @MainActor
  private func assertAX5(_ tour: QATour) throws {
    try tour.requireProbe("ax5=true")
  }

  @MainActor
  private func select(_ tab: Tab, in tour: QATour) throws {
    let target = tour.tab(tab.rawValue)
    if !target.isSelected { try tour.press(target) }
    guard tab == .trends else { return }
    for choice in ["Growth", "Month"] { try tour.press(tour.app.buttons[choice]) }
  }

  /// No title shows: the page has its name, starts below the clock, and the bar stays clear at the bottom.
  @MainActor
  private func assertTitle(
    _ label: String, on tab: Tab, in tour: QATour, before: Bool
  ) throws {
    try tour.require(tour.labeled(label))
    let rows = topRows(on: tab, in: tour)
    try tour.require(rows.first)
    guard !before else { return }

    try tour.check(!tour.app.navigationBars.firstMatch.exists, "\(label) still has a title row.")
    for id in tab.bar {
      let button = tour.app.buttons[id]
      try tour.require(button)
      try tour.check(button.isHittable && button.isEnabled, "\(id) not hittable.")
    }
    let pixels = try TabTitlePixels(screen: tour.app.frame)
    try assertRows(tab, rows: rows, below: tour.app.pageTop, pixels: pixels, tour: tour)
  }

  @MainActor
  private func topRows(on tab: Tab, in tour: QATour) -> (first: XCUIElement, next: XCUIElement) {
    switch tab {
    case .today: (tour.element("runningFeed"), tour.element("logTray"))
    case .trends:
      (
        tour.app.buttons.matching(identifier: "trendsRow").element(boundBy: 0),
        tour.app.buttons.matching(identifier: "trendsRow").element(boundBy: 1)
      )
    }
  }

  @MainActor
  private func assertRows(
    _ tab: Tab, rows: (first: XCUIElement, next: XCUIElement), below top: CGFloat,
    pixels: TabTitlePixels, tour: QATour
  ) throws {
    let first = rows.first.frame
    try tour.check(first.minY >= top, "\(tab.rawValue) content reaches the clock.")
    if tab == .today && tour.mode == "ax5" {
      let bottle = tour.app.buttons["logBottle"]
      try tour.require(bottle)
      try tour.check(bottle.frame.minY >= top, "Log strip reaches the clock.")
      return
    } else if tab == .trends {
      let picker = tour.element("trendsSpan")
      try tour.require(picker)
      let frame = picker.frame
      try tour.check(
        frame.minY >= top && frame.maxY <= first.minY, "Period picker overlaps content.")
    }
    try tour.require(rows.next)
    let next = rows.next.frame
    try tour.check(next.minY >= first.maxY, "\(tab.rawValue) rows overlap.")
    if tab == .today {
      try pixels.assertTimerBand(at: first.midY, tour: tour)
      try tour.check(!tour.element("nextFeedEstimate").exists, "Estimate during nursing.")
    } else {
      try tour.check(min(first.height, next.height) >= 58, "\(tab.rawValue) row below 58 pt.")
    }
  }
}
