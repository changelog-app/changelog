import UIKit
import XCTest

extension ShippedFlowsTests {
  @MainActor
  func redactedWidgetFaces(_ tour: QATour) {
    let mode = tour.appearance
    let privacy = ["-qaWidgetHomePrivacy", "YES"]
    tour.launch(mode, extra: widgetFaceArguments("running", mode: mode) + privacy)
    tour.step("widget-redacted-care-times", flow: "widget") {
      try tour.check(!tour.element("widgetDayLine").exists, "Day line speech must be hidden")
      for size in HomeSize.allCases {
        let face = tour.element("widget-\(size.rawValue)")
        try tour.require(face)
        let labels =
          [face.label]
          + face.descendants(matching: .any).allElementsBoundByIndex.map(\.label)
        let privateSpeech = ["Last feed", "Nursing,", "Feed,", "Last diaper", "Last 12 hours:"]
        try tour.check(
          !labels.contains { label in privateSpeech.contains { label.contains($0) } },
          "\(size): feed, diaper and totals speech must be hidden")
      }
      tour.note = "Check that Care times hides marks, times and totals under privacy redaction."
    }

    tour.launch(mode, extra: quickLogFaceArguments(.idle, mode: mode) + privacy)
    tour.step("widget-redacted-quick-log", flow: "widget") {
      try checkHiddenQuickLog(tour, mode: mode, privacy: privacy)
      tour.note = "Check hidden details keep the same ordered keys and speech whatever runs."
    }
  }

  private struct KeySpeech: Equatable {
    let label: String
    let value: String?
  }

  @MainActor
  private func hiddenKeys(_ tour: QATour) throws -> [[KeySpeech]] {
    try [HomeSize.small, .medium].map { size in
      let face = tour.element("widget-\(size.rawValue)")
      try tour.require(face)
      return face.buttons.allElementsBoundByIndex.map {
        KeySpeech(label: $0.label, value: $0.value.map { String(describing: $0) })
      }
    }
  }

  @MainActor
  private func checkHiddenQuickLog(_ tour: QATour, mode: String, privacy: [String]) throws {
    let idle = try hiddenKeys(tour)
    let small = ["Log bottle", "Log wet diaper", "Log dirty diaper", "Nursing"]
    try tour.check(idle.map { $0.map(\.label) } == [small, small + ["Pump"]], "\(idle)")
    for fixture: QuickLogFixture in [.running, .both] {
      tour.launch(mode, extra: quickLogFaceArguments(fixture, mode: mode) + privacy)
      let running = try hiddenKeys(tour)
      try tour.check(running == idle, "\(fixture): \(running)")
    }
    tour.launch(mode, extra: quickLogFaceArguments(.two, mode: mode) + privacy)
    let chosen = try hiddenKeys(tour)
    let expected = QuickLogFixture.two.buttons(for: .small)
    try tour.check(chosen.map { $0.map(\.label) } == [expected, expected], "\(chosen)")
    tour.launch(mode, extra: quickLogFaceArguments(.added, mode: mode) + privacy)
    let omitted = try hiddenKeys(tour)
    try tour.check(omitted == chosen, "Unselected nursing timer: \(omitted)")
  }

  @MainActor
  private func lockCareTimes(_ tour: QATour) {
    let arguments = widgetFaceArguments("idle", mode: "light") + ["-qaLockCareTimes", "YES"]
    tour.launch("light", extra: arguments)
    tour.step("widget-lock-care-times", audit: true, flow: "widget") {
      let cases = [
        ("idle", "Last feed, 2 hours 5 minutes ago", "45 minutes ago", "5 feeds and 5 diapers"),
        ("running", "Feed in progress, 12 minutes", "45 minutes ago", "6 feeds and 5 diapers"),
        ("not-logged", "Last feed, 2 hours 5 minutes ago", "not logged", "1 feed and 0 diapers"),
        ("old", "Last feed, 14 hours 20 minutes ago", "45 minutes ago", "0 feeds and 1 diaper"),
        (
          "careLong", "Last feed, 12 hours 59 minutes ago", "12 hours 59 minutes ago",
          "0 feeds and 0 diapers"
        ),
      ]
      for (state, feed, diaper, counts) in cases {
        let faces = tour.app.descendants(matching: .any)
          .matching(identifier: "widget-lock-\(state)")
        let face = faces.firstMatch
        try tour.require(face)
        try tour.check(faces.count == 1, "Expected one \(state) widget")
        try tour.check(face.children(matching: .any).count == 0, "Expected one VoiceOver stop")
        let expected = "\(feed). Last diaper, \(diaper). Last 12 hours: \(counts)."
        try tour.check(face.label == expected, "\(state): \(face.label)")
      }
      tour.note =
        "Check plain dots, no shaded hours, and both glyphs below the chart at Large and xxLarge."
        + " VoiceOver keeps full minutes even when the row omits them."
    }
  }

  @MainActor
  func quickLogWidget(_ tour: QATour) {
    quickLogBoards(tour)
    for fixture in QuickLogFixture.allCases {
      tour.launch("light", extra: quickLogFaceArguments(fixture, mode: "light"))
      tour.step("widget-quick-log-\(fixture.rawValue)", audit: true, flow: "widget") {
        for size in [HomeSize.small, .medium] {
          let face = tour.element("widget-\(size.rawValue)")
          try tour.require(face)
          let labels = fixture.observedButtons(in: face)
          try tour.check(labels == fixture.buttons(for: size), "\(size) buttons: \(labels)")
          if fixture == .practice { try tour.require(face.staticTexts["Practice"]) }
          if fixture == .demo { try tour.require(face.staticTexts["Demo"]) }
          if fixture == .unavailable { try tour.require(face.staticTexts["Unavailable"]) }
        }
        try tour.check(!tour.element("widgetDayLine").exists, "Quick log has no day line")
        let medium = tour.element("widget-medium")
        let lastFeed = medium.descendants(matching: .any)
          .matching(NSPredicate(format: "label CONTAINS %@", "Last feed"))
        try tour.check(lastFeed.count == 0, "Quick log must not announce the last feed")
        if fixture == .practice || fixture == .demo || fixture == .unavailable {
          tour.note = "Check that every button opens Changelog without logging."
          return
        }
        try checkQuickLogGrid(medium, tour: tour)
        if fixture.slots != nil {
          tour.note =
            "On device, open Edit Widget for both sizes in light and dark. "
            + "Set slots in this order, check Off and Empty, and verify VoiceOver order."
          return
        }
        tour.note =
          "Check key edges and gaps in light and dark. On device, check that the Home Screen face is one flat "
          + "color, and check Tinted and Clear. "
          + "With an empty log, tap Bottle on the installed widget. "
          + "Cancel the sheet. Check Timeline stays empty and VoiceOver announces no confirmation. "
          + "Run both timers, stop each separately and check both widgets refresh."
      }
    }
  }

  @MainActor
  private func quickLogBoards(_ tour: QATour) {
    for page in QuickLogBoardPage.allCases {
      tour.launch("light", extra: boardArguments(page, mode: "light"))
      tour.step("widget-quick-log-\(page.rawValue)", audit: true, flow: "widget") {
        let board = tour.element("quick-log-board-\(page.rawValue)")
        try tour.require(board)
        try verifyQuickLogBoard(page, in: board)
        switch page {
        case .configured:
          tour.note =
            "On device, upgrade over customized #605 widgets. Check choices, order and Off. "
            + "Check small position names and medium Button 5. With VoiceOver, check slot order, "
            + "Stop session and elapsed time. Log bottle hint: Repeats the last amount and milk type. "
            + "If there’s no previous bottle, opens Changelog."
        case .confirmations:
          tour.note =
            "Tap Bottle twice, then Wet and Dirty. Check glyphs, Logged 2 and separate counts. "
            + "VoiceOver should keep action names and say Logged twice or Logged. Check expiry. "
            + "Repeat Bottle in locked StandBy. Verify the saved amount and milk type in Timeline. "
            + "Check StandBy, Lock Screen and redaction never show or speak confirmations."
        }
      }
    }
  }

  @MainActor
  private func checkQuickLogGrid(_ face: XCUIElement, tour: QATour) throws {
    let keys = face.buttons.allElementsBoundByIndex.map(\.frame)
    let split = keys.count == 5 ? 3 : 2
    let rows = [keys.prefix(split), keys.dropFirst(split)].filter { !$0.isEmpty }
    let bounds = keys.reduce(CGRect.null) { $0.union($1) }
    // Medium's measured content size on a 402 pt iPhone: 313.59 × 128.26.
    try tour.check(abs(bounds.width - 314) <= 1 && abs(bounds.height - 128) <= 1, "\(bounds)")
    for row in rows {
      for (left, right) in zip(row, row.dropFirst()) {
        try tour.check(abs(right.minX - left.maxX - 8) <= 1, "Expected 8 pt between keys")
      }
    }
    if rows.count == 2, let top = rows[0].first, let bottom = rows[1].first {
      try tour.check(abs(bottom.minY - top.maxY - 8) <= 1, "Expected 8 pt between rows")
    }
  }

  @MainActor
  func widgetDayLine(_ tour: QATour) {
    lockCareTimes(tour)
    for (state, kind) in [("idle", "bottle"), ("running", "left"), ("right", "right")] {
      tour.launch("light", extra: widgetFaceArguments(state, mode: "light"))
      tour.step("widget-day-line-\(kind)", audit: true, flow: "widget") {
        let face = tour.element("widget-small")
        try tour.require(face)
        let lines = face.descendants(matching: .any)
          .matching(NSPredicate(format: "label == %@", "Last 12 hours"))
        try tour.check(lines.count == 1, "Expected one day line VoiceOver stop")
        let value = lines.firstMatch.value as? String ?? ""
        try tour.check(value.contains("5 feeds and 5 diapers"), value)
        try tour.check(value.contains("Nursing in progress") == (state != "idle"), value)
        let head = state == "idle" ? "Last feed, bottle" : "Nursing, \(kind) side"
        try tour.require(
          face.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", head)).firstMatch)
        try checkGlyph(kind, in: face, tour: tour)
        let large = tour.element("widget-large")
        try tour.require(large)
        let totals = large.descendants(matching: .any)
          .matching(NSPredicate(format: "label BEGINSWITH %@", "Last 12 hours:"))
        try tour.check(totals.count == 1, "Expected one totals VoiceOver stop")
        let feeds = state == "idle" ? 5 : 6
        try tour.check(
          totals.firstMatch.label.contains(": \(feeds) feeds, "), "Totals must match the line")
        tour.note =
          "Check chart and Large totals directly on the face, with no strip. "
          + "On device, check that the face is one flat color, Tinted and Clear styles and times-only StandBy."
      }
    }
  }

  // The decorative head chip isn't an accessibility element. In the light fixture the bottle
  // has ink on both sides; running nursing fills the active half of the circle in white.
  @MainActor
  private func checkGlyph(_ kind: String, in face: XCUIElement, tour: QATour) throws {
    let image = try XCTUnwrap(face.screenshot().image.cgImage)
    let scale = CGFloat(image.width) / face.frame.width
    // At default text size, Small's 18 pt chip centres a 10 pt glyph inside the margin.
    let rect = CGRect(x: 22 * scale, y: 22 * scale, width: 10 * scale, height: 10 * scale)
    let glyph = try XCTUnwrap(image.cropping(to: rect))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.draw(glyph, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    func ink(_ columns: Range<Int>) -> Int {
      (0..<256).count { index in
        columns.contains(index % 16)
          && (kind == "bottle" ? pixels[index] < 140 : pixels[index] > 180)
      }
    }
    let left = ink(0..<8)
    let right = ink(8..<16)
    let matches =
      switch kind {
      case "left": left > 2 * right
      case "right": right > 2 * left
      default: min(left, right) > 8 && max(left, right) < 2 * min(left, right)
      }
    try tour.check(matches, "Expected \(kind) glyph. Ink: left \(left), right \(right)")
  }
}
