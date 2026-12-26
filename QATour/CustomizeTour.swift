import XCTest

extension ShippedFlowsTests {
  @MainActor
  func customize(_ tour: QATour) {
    let app = tour.app
    for mode in tour.modesIncludingAX5 {
      let suite = ["-qaCustomizeSuite", UUID().uuidString]
      tour.launch(mode, hour: "12", extra: suite + ["-bottleVolumeUnit", "milliliters"])
      if mode != "ax5" { timeShortcuts(tour) }
      liveActivitySetting(tour, mode: mode)
      tour.step("settings-log-buttons", audit: true, flow: "settings") {
        let activity = app.switches["liveActivityEnabled"]
        if activity.value as? String == "0" { try tour.press(activity) }
        try tour.check(activity.value as? String == "1", "Live Activity did not turn back on")
        try tour.reveal([app.buttons["settingsLogButtons"]])
        try tour.pressSettingsAction("settingsLogButtons")
        try tour.require(app.navigationBars["Log buttons"])
        for kind in ["Bottle", "Diaper", "Nursing", "Pump"] {
          try tour.require(app.switches["logButton\(kind)"])
        }
        tour.note = "Check the preview is silent. Use VoiceOver Move up and Move down on a switch."
      }
      guard mode != "ax5" else { continue }
      tour.step("today-pump-hidden") {
        try toggleLogButton("Pump", in: tour)
        try exitLogButtons(in: tour)
        let nursing = app.buttons["logNursing"]
        let tray = tour.element("logTray")
        try tour.require(nursing)
        try tour.check(!app.buttons["logPump"].exists, "Pump still shows on Today")
        try tour.check(
          nursing.frame.width >= tray.frame.width - 34, "Nursing does not span its row")
      }
      tour.step("widget-quick-log-pump-hidden", audit: true, flow: "widget") {
        try checkWidgetPumpHidden(in: tour, mode: mode, suite: suite)
      }
      if mode == "light" { hiddenPumpRemainsLoggable(tour, suite: suite) }
      tour.step("today-bottle-hidden-nursing") {
        tour.launch(mode, hour: "12", extra: suite)
        try tour.press(app.buttons["settings"])
        try tour.pressSettingsAction("settingsLogButtons")
        try toggleLogButton("Pump", in: tour)
        try toggleLogButton("Bottle", in: tour)
        try exitLogButtons(in: tour)
        let nursing = app.buttons["logNursing"]
        try tour.press(nursing)
        try tour.press(app.buttons["Left"])
        let stop = app.buttons["stopNursing"]
        try tour.require(stop)
        try tour.check(!app.buttons["logBottle"].exists, "Bottle still shows")
        try tour.check(app.buttons["logPump"].exists, "Pump did not return")
      }
    }
  }

  @MainActor
  private func liveActivitySetting(_ tour: QATour, mode: String) {
    let app = tour.app
    let activity = app.switches["liveActivityEnabled"]
    tour.step("settings-live-activity-on", audit: true, flow: "settings") {
      if mode == "ax5" {
        try tour.press(app.buttons["settings"])
      } else {
        try tour.press(app.navigationBars["Time shortcuts"].buttons.firstMatch)
      }
      try tour.reveal([activity])
      try tour.check(activity.label == "Live Activity", "Wrong Live Activity label")
      try tour.check(activity.frame.height >= 44, "Live Activity target too small")
      try tour.check(activity.value as? String == "1", "Live Activity should default to on")
    }
    tour.step("settings-live-activity-off", audit: true, flow: "settings") {
      try tour.press(activity)
      try tour.check(activity.value as? String == "0", "Live Activity did not turn off")
    }
  }

  @MainActor
  private func hiddenPumpRemainsLoggable(_ tour: QATour, suite: [String]) {
    let app = tour.app
    tour.step("today-hidden-pump-logging") {
      tour.launch("light", hour: "12", extra: suite)
      try tour.require(app.buttons["logBottle"])
      try tour.check(!app.buttons["logPump"].exists, "Pump was not hidden")
      try tour.press(app.buttons["logAnything"])
      try tour.require(app.buttons["logPicker.pump"])
      tour.launch("light", extra: suite + ["-qaShortcut", "pump"])
      try tour.requireProbe("reply=Pump saved.")
      try tour.require(app.buttons["stopPumping"])
    }
  }

  @MainActor
  private func timeShortcuts(_ tour: QATour) {
    let app = tour.app
    tour.step("settings-customize", flow: "settings") {
      try tour.press(app.buttons["settings"])
      let shortcuts = app.buttons["settingsTimeShortcuts"]
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<4 where !shortcuts.isHittable { scroll.swipeUp() }
      try tour.check(
        shortcuts.value as? String == "5 minutes, 15 minutes, 30 minutes ago. Ring on.",
        "Wrong shortcut summary")
      try tour.check(
        app.buttons["settingsLogButtons"].value as? String == "Bottle, Diaper, Nursing, Pump",
        "Wrong log button order")
    }
    bottleShortcuts(tour)
    tour.step("settings-time-shortcuts", audit: true, flow: "settings") {
      try tour.pressSettingsAction("settingsTimeShortcuts")
      try tour.require(app.navigationBars["Time shortcuts"])
      for index in 1...3 { try tour.require(tour.element("timeShortcut\(index)")) }
      let ring = app.switches["timeRingEnabled"]
      let shortcut = tour.element("timeShortcut1")
      try tour.press(ring)
      defer {
        if ring.value as? String == "0", ring.isHittable { ring.tap() }
      }
      try tour.check(!shortcut.isEnabled, "Shortcuts are enabled with the ring off")
      try tour.press(ring)
      try tour.check(shortcut.isEnabled, "Shortcuts are disabled with the ring on")
      try tour.check(shortcut.value as? String == "5 minutes ago", "Shortcut value was lost")
      try tour.press(shortcut)
      try tour.press(tour.element("customTimeShortcut"))
      let minutes = app.textFields["Minutes"]
      try tour.require(minutes)
      app.replaceText(in: minutes, with: "7")
      try tour.press(app.buttons["Save"])
      try tour.check(shortcut.value as? String == "7 minutes ago", "Custom time did not save")
      tour.note = "With VoiceOver, check each shortcut value and the Time ring switch."
    }
  }

  @MainActor
  private func bottleShortcuts(_ tour: QATour) {
    let app = tour.app
    tour.step("settings-bottle-shortcuts", audit: true, flow: "settings") {
      try tour.pressSettingsAction("settingsBottleShortcuts")
      try tour.require(app.navigationBars["Bottle amount shortcuts"])
      let middle = app.textFields["bottleShortcut2"]
      try tour.require(middle)
      app.replaceText(in: middle, with: "100")
      let save = app.buttons["saveBottleShortcuts"]
      for _ in 0..<4 where !save.isHittable { app.scrollViews.firstMatch.swipeUp() }
      try tour.press(save)
      let bottle = app.buttons["settingsBottleShortcuts"]
      try tour.require(bottle)
      try tour.check(
        (bottle.value as? String)?.contains("60, 100, 120") == true,
        "Bottle shortcuts did not save")
      try tour.press(app.buttons["settingsDone"])
      let log = app.buttons["logBottle"]
      try tour.require(log)
      pressAndDragRadial(log, in: app, radius: 66, degrees: 0)
      try tour.require(tour.banner("Bottle saved"))
      try tour.check(
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "100 mL at"))
          .firstMatch.exists, "Bottle hold did not use the custom middle amount")
      try tour.press(app.buttons["settings"])
    }
  }

  @MainActor
  private func toggleLogButton(_ kind: String, in tour: QATour) throws {
    let control = tour.app.switches["logButton\(kind)"]
    let scroll = tour.app.scrollViews.firstMatch
    for _ in 0..<4 where !control.isHittable { scroll.swipeUp() }
    try tour.press(control)
  }

  @MainActor
  private func exitLogButtons(in tour: QATour) throws {
    try tour.press(tour.app.navigationBars["Log buttons"].buttons.firstMatch)
    try tour.press(tour.app.buttons["settingsDone"])
  }

  @MainActor
  private func checkWidgetPumpHidden(in tour: QATour, mode: String, suite: [String]) throws {
    tour.launch(mode, extra: quickLogFaceArguments(.both, mode: mode) + suite)
    for size in ["small", "medium"] {
      let face = tour.element("widget-\(size)")
      try tour.require(face.buttons["Stop pumping, 6 minutes"])
    }
    tour.launch(mode, extra: quickLogFaceArguments(.idle, mode: mode) + suite)
    let medium = tour.element("widget-medium")
    try tour.require(medium.buttons["Start nursing"])
    try tour.check(!medium.buttons["Start pumping"].exists, "Pump still shows in the widget")
  }
}
