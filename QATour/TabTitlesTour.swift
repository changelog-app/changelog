import UIKit
import XCTest

final class TabTitlesTour: XCTestCase {
  private static let journal = UUID(uuidString: "00000000-0000-4000-8000-000000000346")!
  private static let flow = "tab-titles"
  private static let voiceOver =
    "Manual VoiceOver: enter this tab and confirm the title receives focus and is spoken first."

  private enum Tab: String, CaseIterable {
    case today = "Today"
    case timeline = "Timeline"
    case growth = "Growth"

    var toolbar: [String] {
      switch self {
      case .today: ["settings", "logAnything"]
      case .timeline: ["addEntry"]
      case .growth: ["addMeasurement"]
      }
    }
  }

  @MainActor
  func testEvidence() throws {
    let tour = try QATour()
    let before = ProcessInfo.processInfo.environment["QA_TOUR_TAB_TITLES_CAPTURE_ONLY"] == "1"
    for mode in ["light", "night"] {
      tour.launch(mode, journal: Self.journal, hour: "12")
      for tab in Tab.allCases {
        tour.step("tab-title-\(tab.rawValue.lowercased())", audit: true, flow: Self.flow) {
          tour.note = (before ? "Base capture; inline checks disabled. " : "") + Self.voiceOver
          if tab == .today && !before {
            try tour.require(tour.tab(tab.rawValue))
            let labels = tour.app.tabBars.buttons.allElementsBoundByIndex.map(\.label)
            try tour.check(labels == Tab.allCases.map(\.rawValue), "Unexpected tab bar: \(labels)")
          }
          try select(tab, in: tour)
          try assertTitle(tab.rawValue, on: tab, in: tour, before: before)
        }
      }
    }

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
  func testDarkTitleColor() throws {
    let tour = try QATour()
    tour.launch("dark", journal: Self.journal, hour: "12")
    for tab in Tab.allCases {
      try select(tab, in: tour)
      try assertTitle(tab.rawValue, on: tab, in: tour, before: false, geometry: false)
    }
  }

  @MainActor
  private func assertAX5(_ tour: QATour) throws {
    try tour.requireProbe("ax5=true")
  }

  @MainActor
  private func select(_ tab: Tab, in tour: QATour) throws {
    let target = tour.tab(tab.rawValue)
    if !target.isSelected { try tour.press(target) }
  }

  @MainActor
  private func assertTitle(
    _ label: String, on tab: Tab, in tour: QATour, before: Bool, geometry: Bool = true
  ) throws {
    let bar = tour.app.navigationBars[label]
    let title = bar.staticTexts[label]
    try tour.require(bar)
    try tour.require(title)
    let rows = topRows(on: tab, in: tour)
    try tour.require(rows.first)
    let buttons = tab.toolbar.map { id in
      let button = bar.buttons[id]
      if before && id == "settings" && !button.exists {
        let menu = bar.buttons["journalMenu"]
        return menu.exists ? menu : bar.buttons["backupSettings"]
      }
      return button
    }
    for button in buttons { try tour.require(button) }
    guard !before else { return }

    let barFrame = bar.frame
    let titleFrame = title.frame
    try tour.check(!titleFrame.isEmpty && barFrame.contains(titleFrame), "\(label) title clipped.")
    for button in buttons {
      let buttonFrame = button.frame
      try tour.check(button.isHittable && button.isEnabled, "\(button.identifier) not hittable.")
      try tour.check(!titleFrame.intersects(buttonFrame), "\(label) overlaps \(button.identifier).")
      try tour.check(abs(titleFrame.midY - buttonFrame.midY) <= 2, "\(label) is not inline.")
    }
    let pixels = try TabTitlePixels(screen: tour.app.frame)
    try pixels.assertTextPrimary(in: titleFrame, mode: tour.mode, title: label, tour: tour)
    if geometry {
      try assertRows(tab, rows: rows, below: barFrame, pixels: pixels, tour: tour)
    }
  }

  @MainActor
  private func topRows(on tab: Tab, in tour: QATour) -> (first: XCUIElement, next: XCUIElement) {
    switch tab {
    case .today: (tour.element("runningFeed"), tour.element("runningPump"))
    case .timeline:
      (
        tour.app.buttons.matching(identifier: "timelineRow").element(boundBy: 0),
        tour.app.buttons.matching(identifier: "timelineRow").element(boundBy: 1)
      )
    case .growth:
      (
        tour.app.buttons.matching(identifier: "growthRow").element(boundBy: 0),
        tour.app.buttons.matching(identifier: "growthRow").element(boundBy: 1)
      )
    }
  }

  @MainActor
  private func assertRows(
    _ tab: Tab, rows: (first: XCUIElement, next: XCUIElement), below bar: CGRect,
    pixels: TabTitlePixels, tour: QATour
  ) throws {
    let first = rows.first.frame
    try tour.check(first.minY >= bar.maxY, "\(tab.rawValue) content overlaps title.")
    if tab == .today && tour.mode == "ax5" {
      let bottle = tour.app.buttons["logBottle"]
      try tour.require(bottle)
      try tour.check(bottle.frame.minY >= bar.maxY, "Log strip overlaps title.")
      return
    } else if tab == .growth {
      let picker = tour.app.segmentedControls["growthDisplayUnits"]
      try tour.require(picker)
      let frame = picker.frame
      try tour.check(
        frame.minY >= bar.maxY && frame.maxY <= first.minY, "Growth picker overlaps content.")
    }
    try tour.require(rows.next)
    let next = rows.next.frame
    try tour.check(next.minY >= first.maxY, "\(tab.rawValue) rows overlap.")
    if tab == .today {
      try pixels.assertTimerBand(at: first.midY, tour: tour)
      try pixels.assertTimerBand(at: next.midY, tour: tour)
      try tour.check(!tour.element("nextFeedEstimate").exists, "Estimate during nursing.")
    } else {
      try tour.check(min(first.height, next.height) >= 58, "\(tab.rawValue) row below 58 pt.")
    }
  }
}
