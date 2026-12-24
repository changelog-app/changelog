import XCTest

extension ShippedFlowsTests {
  @MainActor
  func radialQuickLog(_ tour: QATour) {
    radialHeldLabel(tour, mode: tour.appearance)
    radialTimeLabels(tour, mode: tour.appearance)
    radialEntries(tour, mode: tour.appearance)
    radialNursing(tour, mode: tour.appearance)
    guard tour.appearance == "light" else { return }
    radialPumping(tour)
    radialTimeLabels(tour, mode: "ax5")

    tour.launch("ax5")
    tour.step("radial-ax5-banner", audit: true, flow: "radial") {
      try tour.requireProbe("ax5=true")
      try dragRadial("logDiaper", in: tour)
      try requireRadialBanner("Dirty diaper saved", in: tour)
      tour.note = "Post-release evidence. XCTest returns after the finger lifts."
    }
  }

  @MainActor
  private func radialTimeLabels(_ tour: QATour, mode: String) {
    tour.launch(
      mode,
      extra: [
        "-qaRadialPreview", "YES", "-qaRadialTimePreview", "YES",
        "-quickLogShortcutMinutes", "15,90,119",
      ])
    tour.step("radial-time-labels", flow: "radial") {
      try dragRadial("logDiaper", in: tour, radius: 16)
      let readout = tour.element("radialReadout")
      try tour.require(readout)
      let labels = [(15, "15min"), (90, "1h 30min"), (119, "1h 59min")]
      var frames: [CGRect] = []
      for (value, label) in labels {
        let segment = tour.element("radialSegment.time.\(value)")
        try tour.require(segment)
        try tour.check(segment.label == label, "Expected \(label), got \(segment.label)")
        try tour.check(
          !frames.contains { $0.intersects(segment.frame) }, "Time labels overlap")
        frames.append(segment.frame)
      }
      try tour.check(
        readout.label.contains("\(labels[1].1) ago"), "Time label differs from the readout")
    }
  }

  @MainActor
  private func radialEntries(_ tour: QATour, mode: String) {
    let app = tour.app
    tour.launch(mode, extra: ["-bottleVolumeUnit", "milliliters"])
    tour.step("radial-diaper-undo", flow: "radial") {
      try dragRadial("logDiaper", in: tour, radius: 120)
      try requireRadialBanner("Dirty diaper saved", detail: "15 minutes ago", in: tour)
      tour.note = "Post-release evidence. XCTest returns after the finger lifts."
      tour.preserveEvidence(audit: false)
      try tour.press(app.buttons["bannerUndo"])
      try tour.press(tour.tab("Timeline"))
      try tour.require(app.staticTexts["No entries yet."])
      try tour.press(tour.tab("Today"))
      if mode == "dark" { try tour.requireDarkPixels() }
    }
    tour.step("radial-bottle-edit", flow: "radial") {
      try tour.press(app.buttons["logBottle"])
      try tour.press(app.buttons["Formula"])
      try tour.press(app.buttons["amountChip120"])
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved"))

      let before = Date()
      try dragRadial("logBottle", in: tour, radius: 120)
      try tour.check(!app.buttons["saveBottle"].exists, "Radial release opened the Bottle sheet")
      let times = [before, Date()].map {
        $0.addingTimeInterval(-900).formatted(
          .dateTime.hour().minute().locale(Locale(identifier: "en_US")))
      }
      try requireRadialBanner("Bottle saved, formula", in: tour)
      try tour.check(
        times.contains { app.staticTexts["120 mL at \($0)"].exists },
        "Bottle banner did not repeat the last amount 15 minutes ago")
      tour.preserveEvidence(audit: false)
      try tour.press(app.buttons["bannerEdit"])
      try tour.require(app.navigationBars["Edit entry"])
      try tour.require(app.buttons["entrySave"])
      let amount = tour.element("amountValue")
      try tour.require(amount)
      try tour.check(amount.value as? String == "120 milliliters", "Edit opened the wrong bottle")
      try tour.press(app.buttons["Cancel"])
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Bottle, 120 milliliters, formula"))
      try tour.check(
        tour.rows("Bottle, 120 milliliters, formula").count == 2, "Wrong repeated bottle amount")
      try tour.check(tour.rows("Bottle").count == 2, "Expected one bottle from each gesture")
    }
  }

  @MainActor
  private func radialHeldLabel(_ tour: QATour, mode: String) {
    tour.launch(mode, extra: ["-qaRadialPreview", "YES"])
    tour.step("radial-held-label", flow: "radial") {
      try dragRadial("logDiaper", in: tour, radius: 16)
      let preview = tour.element("qaRadialRing")
      let label = tour.element("radialHeldLabel")
      let hub = tour.element("radialCancelHub")
      try tour.require(preview)
      try tour.require(label)
      try tour.require(hub)
      try tour.check(
        preview.label == "Diaper" && label.label == "Diaper", "Expected full Diaper label")
      let button = tour.app.buttons["logDiaper"]
      let (text, bounds) = try renderedRadialLabel(in: button, title: "Diaper")
      try tour.check(text == "Diaper" && !bounds.intersects(hub.frame), "Held Diaper label clipped")
      if mode == "dark" { try tour.requireDarkPixels() }
    }
    if mode != "light" { return }
    tour.step("radial-hub-cancel", flow: "radial") {
      try tour.check(!tour.element("radialSavedBanner").exists, "Hub release saved an entry")
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.app.staticTexts["No entries yet."])
      try tour.press(tour.tab("Today"))
    }
  }

  @MainActor
  private func radialNursing(_ tour: QATour, mode: String) {
    let app = tour.app
    let journal = UUID()
    let options = ["-qaRadialClock", "YES"]
    tour.launch(mode, journal: journal, hour: "12", extra: options)
    if mode == "light" {
      tour.step("radial-nursing-undo", flow: "radial") {
        try dragRadial("logNursing", in: tour, fromLeft: 16, radius: 120)
        let start = try XCTUnwrap(Calendar.current.date(from: DateComponents(hour: 11, minute: 30)))
        let time = start.formatted(.dateTime.hour().minute().locale(Locale(identifier: "en_US")))
        try requireRadialBanner("Feed started", detail: "Both sides, at \(time)", in: tour)
        try tour.press(app.buttons["bannerUndo"])
        try tour.require(app.buttons["logNursing"])
        try tour.press(tour.tab("Timeline"))
        try tour.require(app.staticTexts["No entries yet."])
        try tour.press(tour.tab("Today"))
      }
    }
    tour.step("radial-nursing-start", flow: "radial") {
      // Cross Both, then select its rightmost time wedge (30 minutes).
      try dragRadial("logNursing", in: tour, fromLeft: 16, radius: 120)
      try requireRadialBanner("Feed started", detail: "Both", in: tour)
      try tour.require(app.buttons["stopNursing"])
    }
    tour.step("radial-nursing-stop", flow: "radial") {
      // A 15-minute backdate ends the 11:30 start after 59 seconds.
      tour.launch(mode, journal: journal, extra: options + ["-qaNow", "2026-12-15T11:45:59"])
      try dragRadial("stopNursing", in: tour, radius: 16)
      try tour.require(app.buttons["stopNursing"])
      try dragRadial("stopNursing", in: tour)
      try requireRadialBanner("Feed saved", detail: "under 1 minute", in: tour)
      try tour.check(!tour.banner("Feed saved").exists, "Radial release also fired a plain stop")
      tour.preserveEvidence(audit: false)
      let detail = app.staticTexts
        .matching(
          NSPredicate(format: "label BEGINSWITH 'Ended' AND label ENDSWITH 'under 1 minute'")
        )
        .firstMatch
      let text = try renderedText(in: detail)
      try tour.check(text.hasSuffix("under 1 min"), text)
      try tour.require(app.buttons["logNursing"])
    }
    tour.step("timeline-radial-nursing-duration", flow: "timeline") {
      try tour.press(tour.tab("Timeline"))
      let row = tour.row("Nursing, both, under 1 minute")
      try tour.require(row)
      try tour.reveal([row])
      let text = try renderedText(in: row)
      try tour.check(text.contains("under 1 min"), text)
      try tour.check(tour.rows("Nursing").count == 1, "Expected one completed nursing entry")
    }
  }

  @MainActor
  private func radialPumping(_ tour: QATour) {
    let app = tour.app
    let journal = UUID()
    let options = ["-bottleVolumeUnit", "milliliters", "-qaRadialClock", "YES"]
    tour.launch("light", journal: journal, hour: "12", extra: options)
    tour.step("radial-pump-amount", flow: "radial") {
      try dragRadial("logPump", in: tour)
      try requireRadialBanner("Pump saved, 90 mL", in: tour)
      tour.preserveEvidence(audit: false)
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Pump, 90 milliliters"))
      try tour.press(tour.tab("Today"))
    }
    tour.step("radial-pump-stop", flow: "radial") {
      try tour.press(app.buttons["logPump"])
      try tour.press(app.buttons["Start pumping"])
      try tour.require(app.buttons["stopPumping"])
      // Advance the QA clock. Both the start and backdated end stay in the past.
      tour.launch("light", journal: journal, hour: "13", extra: options)
      try dragRadial("stopPumping", in: tour)
      let skip = app.buttons["skipPumpAmount"]
      try tour.require(skip)
      try tour.require(tour.labeled("Pump saved, 45 minutes"))
      tour.preserveEvidence(audit: false)
      try tour.press(skip)
      try tour.require(app.buttons["logPump"])
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Pump, 45 minutes"))
      try tour.check(tour.rows("Pump").count == 2, "Expected a finished preset and a stopped pump")
    }
  }

  @MainActor
  private func requireRadialBanner(
    _ title: String, detail: String? = nil, in tour: QATour
  ) throws {
    let banner = tour.app.staticTexts["radialSavedBanner"]
    try tour.require(banner)
    try tour.check(
      banner.isHittable && banner.label == title, "Expected \(title); got \(banner.label)")
    if let detail {
      let text = tour.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", detail))
      try tour.require(text.firstMatch)
    }
    for (id, label) in [("bannerUndo", "Undo"), ("bannerEdit", "Edit")] {
      let action = tour.app.buttons[id]
      try tour.require(action)
      try tour.check(
        action.isHittable && action.isEnabled && action.label == label,
        "Missing banner action \(label)")
    }
  }

  @MainActor
  private func dragRadial(
    _ id: String, in tour: QATour, fromLeft degrees: CGFloat = 0, radius: CGFloat = 66
  ) throws {
    let app = tour.app
    let button = app.buttons[id]
    try tour.require(button)
    if tour.mode == "ax5" { try tour.reveal([button]) }
    try tour.check(button.isHittable && button.isEnabled, "Cannot hold \(id)")

    pressAndDragRadial(
      button, in: app, radius: radius, degrees: degrees, scale: tour.mode == "ax5" ? 1.42 : 1)
  }
}
