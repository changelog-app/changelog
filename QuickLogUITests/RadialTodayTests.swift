import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func testRadialQuickLogLight() throws {
    try exerciseRadialNursing(.light)
    try captureRadialRings(.light)
    try captureBottleHistory(.light)
    try captureRadialTimeLabels(.light)
  }

  @MainActor
  func testRadialQuickLogDark() throws {
    try exerciseRadialNursing(.dark)
    try captureRadialRings(.dark)
    try captureBottleHistory(.dark)
    try captureRadialTimeLabels(.dark)
  }

  @MainActor
  func testRadialBottleTapAndDrag() throws {
    let app = try launchRadialFixture(.light, clock: true)
    let bottle = app.buttons["logBottle"]
    let saveBottle = app.buttons["saveBottle"]
    let banner = app.staticTexts["radialSavedBanner"]
    dragRadial(bottle, in: app, radius: 16)
    XCTAssertFalse(saveBottle.exists)
    XCTAssertFalse(banner.exists)
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    XCTAssertTrue(app.staticTexts["No entries yet."].waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Today"])

    dragRadial(bottle, in: app, radius: 120)
    XCTAssertTrue(banner.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(banner.label.hasPrefix("Bottle saved"))
    let detail = NSPredicate(format: "label BEGINSWITH %@", "90 mL at 11:45")
    XCTAssertTrue(app.staticTexts.matching(detail).firstMatch.exists)
    XCTAssertFalse(saveBottle.exists)
    tapWhenEnabled(bottle)
    XCTAssertTrue(saveBottle.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(rows.firstMatch.label.hasPrefix("Bottle, 90 milliliters"))
    XCTAssertEqual(rows.count, 1)
  }

  @MainActor
  private func exerciseRadialNursing(_ palette: Palette) throws {
    let app = try launchRadialFixture(palette, clock: true)
    let banner = app.staticTexts["radialSavedBanner"]
    dragRadial(app.buttons["logNursing"], in: app, radius: 120)
    waitForLabel(banner, "Feed started", in: app)
    let start = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Both sides, at 11:45"))
    XCTAssertTrue(start.firstMatch.exists, "Expected a 15-minute backdated start")
    let stop = app.buttons["stopNursing"]
    dragRadial(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists, "Releasing inside the hub must not activate Stop")
    dragRadial(stop, in: app, radius: 66, degrees: -40)
    let receipt = app.staticTexts.matching(identifier: "radialSavedBanner")
      .matching(NSPredicate(format: "label == %@", "Feed saved")).firstMatch
    XCTAssertTrue(
      receipt.waitForExistence(timeout: Self.busyTimeout), "Stop did not show a radial receipt")
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Nursing"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    let label = rows.firstMatch.label
    XCTAssertTrue(
      label.hasPrefix("Nursing, both, 10 min"), "Expected a backdated stop, got \(label)")
    XCTAssertEqual(rows.count, 1)
  }

  @MainActor
  func testStopNursingTapAfterRadialCancel() throws {
    let app = try launchRadialFixture(.light, clock: false)
    let start = app.buttons["logNursing"]
    let stop = app.buttons["stopNursing"]
    let running = element("runningFeed", in: app)
    choose(app.buttons["Left"], from: start)
    waitForLabel(running, "Nursing, left side", in: app)
    dragRadial(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists)
    XCTAssertTrue(running.exists)
    XCTAssertFalse(app.staticTexts["radialSavedBanner"].exists)
    tapWhenEnabled(stop)
    assertSaved("Feed saved", in: app)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))

    choose(app.buttons["Right"], from: start)
    waitForLabel(running, "Nursing, right side", in: app)
    tapWhenEnabled(stop)
    assertSaved("Feed saved", in: app)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    assertSavedRow("timelineRow", prefix: "Nursing, left", in: app)
    assertSavedRow("timelineRow", prefix: "Nursing, right", in: app)
  }

  @MainActor
  private func launchRadialFixture(
    _ palette: Palette, clock: Bool, preview: Bool = false, historyPreview: Bool = false
  ) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ] + (clock ? ["-qaNow", "2026-12-15T12:00", "-qaRadialClock", "YES"] : [])
        + (preview ? ["-qaRadialPreview", "YES", "-qaTestDynamicType", "YES"] : [])
        + (historyPreview ? ["-qaBottleHistoryPreview", "YES"] : []))
  }

  @MainActor
  private func captureBottleHistory(_ palette: Palette) throws {
    let app = try launchRadialFixture(palette, clock: true, preview: true, historyPreview: true)
    let bottle = app.buttons["logBottle"]
    tapWhenEnabled(bottle)
    tapWhenEnabled(app.buttons["Formula"])
    tapWhenEnabled(app.buttons["amountChip120"])
    tapWhenEnabled(app.buttons["saveBottle"])
    XCTAssertTrue(app.buttons["saveBottle"].waitForNonExistence(timeout: Self.busyTimeout))
    let banner = app.staticTexts["radialSavedBanner"]
    XCTAssertTrue(banner.waitForNonExistence(timeout: Self.busyTimeout))

    dragRadial(bottle, in: app, radius: 16)
    let readout = element("radialReadout", in: app)
    XCTAssertTrue(readout.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(readout.label.contains("120 mL"))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "radial-bottle-history-\(palette.rawValue)"
    shot.lifetime = .keepAlways
    add(shot)
    XCTAssertFalse(banner.exists)
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(rows.count, 1)
  }

  @MainActor
  private func captureRadialTimeLabels(_ palette: Palette) throws {
    for ax5 in palette == .light ? [false, true] : [false] {
      let timeArgs = [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T10:00", "-qaRadialClock", "YES",
        "-qaRadialPreview", "YES", "-qaRadialTimePreview", "YES",
        "-quickLogShortcutMinutes", "15,90,119",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ]
      let axArgs = [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
      let app = try launchOnFreshSimulator(palette, arguments: timeArgs + (ax5 ? axArgs : []))
      let size = ax5 ? "-ax5" : ""
      captureTimeLabels(
        "radial-time\(size)-\(palette.rawValue)", button: app.buttons["logDiaper"], in: app)

      let log = app.buttons["logNursing"]
      for _ in 0..<3 where !log.isHittable { app.scrollViews.firstMatch.swipeUp() }
      choose(app.buttons["Both"], from: log)
      let stop = app.buttons["stopNursing"].firstMatch
      XCTAssertTrue(stop.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertTrue(stop.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
      app.terminate()
      app.launchArguments = app.launchArguments.map {
        $0 == "2026-12-15T10:00" ? "2026-12-15T12:00" : $0
      }
      app.launch()
      captureTimeLabels(
        "radial-stop-time\(size)-\(palette.rawValue)", button: stop, in: app)
    }
  }

  @MainActor
  private func captureTimeLabels(_ name: String, button: XCUIElement, in app: XCUIApplication) {
    dragRadial(button, in: app, radius: 16)
    let labels = [(15, "15min"), (90, "1h 30min"), (119, "1h 59min")]
    var bounds: [CGRect] = []
    for (minutes, value) in labels {
      let segment = element("radialSegment.time.\(minutes)", in: app)
      waitForLabel(segment, value, in: app)
      XCTAssertTrue(settled(segment))
      let frame = segment.frame
      XCTAssertTrue(app.frame.contains(frame), "\(value) is clipped")
      XCTAssertFalse(bounds.contains { $0.intersects(frame) }, "\(value) overlaps another label")
      bounds.append(frame)
    }
    XCTAssertGreaterThan(bounds[1].height, bounds[0].height * 1.5)
    let readout = element("radialReadout", in: app)
    XCTAssertTrue(readout.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(readout.label.contains("\(labels[1].1) ago"), readout.label)

    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor
  private func captureRadialRings(_ palette: Palette) throws {
    let app = try launchRadialFixture(palette, clock: false, preview: true)
    try captureRadialSlots(
      [
        ("logBottle", "Bottle"), ("logDiaper", "Diaper"),
        ("logNursing", "Nursing"), ("logPump", "Pump"),
      ], palette: palette, in: app)

    setRadialTextSize("large", in: app)
    dragRadial(app.buttons["logNursing"], in: app, radius: 120)
    try assertBackdatedTimer("runningFeed", in: app)
    // The Pump ring logs a finished pump. Use the start sheet for an open timer.
    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.pump"])
    for _ in 0..<3 { tapWhenEnabled(app.buttons["whenEarlier"]) }
    tapWhenEnabled(app.buttons["startPump"])
    try assertBackdatedTimer("runningPump", in: app)
    try captureRadialSlots(
      [
        ("stopNursing", "Stop nursing"), ("stopPumping", "Stop pumping"),
      ], palette: palette, in: app)
  }

  @MainActor
  private func assertBackdatedTimer(_ id: String, in app: XCUIApplication) throws {
    let timer = element(id, in: app)
    XCTAssertTrue(timer.waitForExistence(timeout: Self.busyTimeout))
    let value = try XCTUnwrap(timer.value as? String)
    XCTAssertTrue(value.hasPrefix("15 minutes") || value.hasPrefix("16 minutes"), value)
  }

  @MainActor
  private func setRadialTextSize(_ size: String, in app: XCUIApplication) {
    let probe = app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(NSPredicate(format: "value CONTAINS %@", "size=\(size);")).firstMatch
    for _ in 0..<3 {
      notify_post("com.kivarsha.changelog.qa-text-size.\(size)")
      if probe.waitForExistence(timeout: 5) { return }
    }
    XCTFail("Expected Dynamic Type size \(size)")
  }

  @MainActor
  private func captureRadialSlots(
    _ slots: [(String, String)], palette: Palette, in app: XCUIApplication
  ) throws {
    for size in ["large", "xxxLarge"] {
      // The narrowest button at the largest size is the one that drops its label.
      let slots = size == "large" ? slots : slots.filter { $0.0 == "stopPumping" }
      if slots.isEmpty || (size == "xxxLarge" && palette == .dark) { continue }
      setRadialTextSize(size, in: app)
      for (id, slot) in slots {
        let button = app.buttons[id]
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
        XCTAssertTrue(settled(button))
        let frame = button.frame
        let edge = frame.midX <= app.frame.midX + 1 ? frame.maxX - 24 : frame.minX + 24
        try checkHeldFace(button, slot: slot, touchX: edge, expectLabel: true, in: app)
        let slug = slot.lowercased().replacingOccurrences(of: " ", with: "-")
        let suffix = size == "large" ? "-large" : ""
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "radial-\(slug)\(suffix)-\(palette.rawValue)"
        shot.lifetime = .keepAlways
        add(shot)
        let expectFallback = size == "xxxLarge" && id == "stopPumping" && frame.width <= 190
        try checkHeldFace(
          button, slot: slot, touchX: frame.midX, expectLabel: expectFallback ? false : nil,
          in: app)
      }
    }
  }

  @MainActor
  private func checkHeldFace(
    _ button: XCUIElement, slot: String, touchX: CGFloat, expectLabel: Bool?,
    in app: XCUIApplication
  ) throws {
    let label = button.label
    let frame = button.frame
    pressAndDragRadial(button, in: app, radius: 16, degrees: 0, touchX: touchX)
    let preview = element("qaRadialRing", in: app)
    waitForLabel(preview, slot, in: app)
    let hub = element("radialCancelHub", in: app)
    XCTAssertTrue(hub.exists)
    let hubX = hub.frame.midX
    XCTAssertEqual(hubX, touchX, accuracy: 2)
    XCTAssertEqual(hub.frame.midY, frame.midY, accuracy: 2)
    let heldLabel = element("radialHeldLabel", in: app)
    let glyph = element("radialHeldGlyphOnly", in: app)
    if expectLabel == true {
      XCTAssertTrue(heldLabel.waitForExistence(timeout: Self.busyTimeout), "Expected \(slot) label")
    }
    let hasLabel = heldLabel.exists
    if let expectLabel { XCTAssertEqual(hasLabel, expectLabel, "Unexpected held face for \(slot)") }
    XCTAssertNotEqual(hasLabel, glyph.exists, "Expected exactly one held label or fallback glyph")
    let content = hasLabel ? heldLabel : glyph
    XCTAssertEqual(content.label, slot)
    let contentFrame: CGRect
    if hasLabel {
      let (rendered, bounds) = try renderedRadialLabel(in: button, title: slot)
      XCTAssertEqual(rendered, slot)
      contentFrame = bounds
    } else {
      let probe = element("qaRadialGlyphBounds", in: app)
      XCTAssertTrue(probe.exists)
      let value = try XCTUnwrap(probe.value as? String)
      let parts = value.split(separator: ",").compactMap { Double($0) }
      guard parts.count == 4 else {
        XCTFail("Invalid glyph bounds: \(value)")
        return
      }
      contentFrame = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
    let context =
      "\(slot): touchX=\(touchX), hubX=\(hubX), \(preview.value ?? ""), "
      + "rendered=\(contentFrame), accessibility=\(content.frame)"
    XCTAssertFalse(contentFrame.isEmpty, context)
    XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(contentFrame), context)
    let clearance =
      contentFrame.midX < touchX
      ? touchX - contentFrame.maxX
      : contentFrame.minX - touchX
    XCTAssertGreaterThanOrEqual(clearance, 33, context)
    XCTAssertEqual(button.label, label)
    XCTAssertEqual(button.frame, frame)
    XCTAssertFalse(app.staticTexts["radialSavedBanner"].exists)
  }

  @MainActor
  private func dragRadial(
    _ button: XCUIElement, in app: XCUIApplication, radius: CGFloat, degrees: CGFloat = 0
  ) {
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertTrue(settled(button))
    XCTAssertTrue(button.isHittable)
    pressAndDragRadial(button, in: app, radius: radius, degrees: degrees)
  }
}
