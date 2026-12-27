import XCTest

extension QATourTests {
  private enum ExitDialog: String {
    case leave, remove, delete, erase

    var trigger: String { self == .erase ? "erase-phone" : "caregiver\(rawValue.capitalized)" }
    var confirm: String { self == .erase ? "Erase this iPhone" : rawValue.capitalized }

    var consequence: String {
      switch self {
      case .leave: "Your partner keeps the shared log."
      case .remove: "Partner’s iPhones stay there."
      case .delete: "including ones your partner logged."
      case .erase: "Older iPhone backups"
      }
    }
  }

  @MainActor
  func sharingExits(at mode: Mode) {
    ownerExits(at: mode)
    switchOff(owner: false) {
      joinLog(at: mode)
      XCTAssertTrue(element("caregiverJoined").waitForExistence(timeout: 10))
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
    }
    exerciseDialog(.leave) {
      self.joinLog(at: mode)
      XCTAssertTrue(self.element("caregiverJoined").waitForExistence(timeout: 10))
      XCTAssertFalse(self.app.buttons["caregiverDelete"].exists)
      XCTAssertFalse(self.app.buttons["caregiverRemove"].exists)
      XCTAssertFalse(self.app.buttons["erase-phone"].exists)
    } result: {
      self.requireEnded()
    }

    if mode == .light {
      step("caregiver-rejoin-choice", flow: "caregivers") {
        // Asks again only because this iPhone has something the log lacks.
        press(app.navigationBars["Caregivers"].buttons.firstMatch)
        press(app.buttons["settingsDone"])
        press(app.buttons["logDiaper"])
        press(app.buttons["Wet"])
        assertSaved("Wet diaper saved")
        openCaregivers()
        press(app.buttons["caregiverJoin"])
        press(app.buttons["caregiverFakeScan"])
        press(app.buttons["caregiverSubmit"])
        let summary = element("caregiverSummary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertTrue(summary.label.hasPrefix("133 entries · Jan 3 to "), summary.label)
        XCTAssertTrue(app.buttons["caregiverAdd"].exists)
        XCTAssertTrue(app.buttons["caregiverArchive"].exists)
        XCTAssertFalse(element("caregiverJoined").exists)
      }
    }
    step("caregiver-peer-ended", flow: "caregivers") {
      joinLog(at: mode, extra: ["-qaMemberRemoved", "YES"])
      // Stay foregrounded: no refresh, new event or navigation may drive this transition.
      requireEnded()
    }
    erasePhone(at: mode)
    unconfirmedErase(at: mode)
    interruptedErase(at: mode)
  }

  @MainActor
  func switchOff(owner: Bool, setup: () -> Void = {}) {
    let route = owner ? "caregiver-end-sharing" : "caregiver-switch-leave"
    let toggle = app.switches["settingsSyncSwitch"]
    let action = owner ? app.buttons["confirmEndSharing"] : app.alerts.buttons["Leave"]
    step("\(route)-dialog", flow: "caregivers") {
      setup()
      XCTAssertTrue(toggle.waitForExistence(timeout: 5))
      XCTAssertEqual(toggle.value as? String, "1")
      XCTAssertTrue(toggle.isEnabled)
      press(toggle)
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      if owner {
        XCTAssertTrue(app.staticTexts["End sharing for everyone?"].exists)
        XCTAssertEqual(action.label, "End sharing")
        XCTAssertTrue(text(startingWith: "Everyone stops syncing").exists)
        XCTAssertTrue(text(startingWith: "Each device keeps its entries").exists)
      } else {
        let copy = NSPredicate(format: "label CONTAINS %@", ExitDialog.leave.consequence)
        XCTAssertTrue(app.alerts.staticTexts.matching(copy).firstMatch.exists)
      }
    }
    step("\(route)-cancel", flow: "caregivers") {
      press(app.buttons["Cancel"])
      XCTAssertTrue(action.waitForNonExistence(timeout: 5))
      XCTAssertEqual(toggle.value as? String, "1")
      XCTAssertTrue(toggle.isEnabled)
    }
    step("\(route)-result", flow: "caregivers") {
      press(toggle)
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      press(action)
      let off = app.switches.matching(identifier: "settingsSyncSwitch")
        .matching(NSPredicate(format: "value == %@", "0")).firstMatch
      XCTAssertTrue(off.waitForExistence(timeout: 10))
      pressSettingsRow("settingsCaregivers")
      requireEnded()
    }
  }

  @MainActor
  func deleteEndedLog() {
    let delete = app.buttons["caregiverDeleteEnded"]
    step("caregiver-delete-ended-dialog", flow: "caregivers") {
      XCTAssertTrue(delete.waitForExistence(timeout: 10))
      press(delete)
      XCTAssertTrue(app.alerts["Delete ended log?"].waitForExistence(timeout: 5))
    }
    step("caregiver-delete-ended-result", flow: "caregivers") {
      press(app.alerts.buttons["Cancel"])
      XCTAssertTrue(delete.waitForExistence(timeout: 5))
      press(delete)
      press(app.alerts.buttons["Delete"])
      XCTAssertTrue(app.alerts["Delete ended log?"].waitForNonExistence(timeout: 5))
      XCTAssertTrue(delete.waitForNonExistence(timeout: 10))
    }
  }

  @MainActor
  private func ownerExits(at mode: Mode) {
    exerciseDialog(.remove) {
      self.launchCaregivers(mode, role: "owner")
      self.openCaregivers()
      let actions = [
        "caregiverCreate", "caregiverSubmit", "caregiverInvite", "caregiverShowCode",
        "caregiverRefresh",
      ]
      for id in actions { self.press(self.app.buttons[id]) }
      XCTAssertFalse(self.app.buttons["caregiverLeave"].exists)
      XCTAssertFalse(self.app.buttons["erase-phone"].exists)
      let remove = self.app.buttons["caregiverRemove"]
      XCTAssertTrue(remove.waitForExistence(timeout: 5))
      XCTAssertTrue(remove.label.contains("Partner"))
    } result: {
      XCTAssertTrue(self.app.buttons["caregiverRemove"].waitForNonExistence(timeout: 10))
      XCTAssertTrue(self.element("caregiverOwner").exists)
      self.requireHealthyCaregivers("Just you")
    }
    exerciseDialog(.delete) {
      XCTAssertTrue(self.element("caregiverOwner").exists)
    } result: {
      self.requireEnded()
    }
  }

  @MainActor
  private func joinLog(at mode: Mode, extra: [String] = []) {
    launchCaregivers(mode, role: "join", extra: extra)
    openCaregivers()
    for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit", "caregiverAdd"] {
      press(app.buttons[id])
    }
  }

  @MainActor
  private func requireEnded() {
    let ended = element("caregiverSharingEnded")
    XCTAssertTrue(ended.waitForExistence(timeout: 15))
    XCTAssertEqual(ended.label, "Sharing ended. Entries stay on this iPhone.")
    let join = app.buttons["caregiverJoin"]
    XCTAssertEqual(join.label, "Join a partner’s log")
    XCTAssertEqual(join.value as? String, "Scan a new invite")
    let restart = app.buttons["caregiverRestart"]
    XCTAssertTrue(restart.exists)
    XCTAssertLessThan(join.frame.minY, restart.frame.minY)
    XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
    XCTAssertFalse(app.buttons["erase-phone"].exists)
  }
}

extension QATourTests {
  @MainActor
  private func interruptedErase(at mode: Mode) {
    let journal = UUID()
    let fixture = ["--fake-account-erase-interrupted"]
    step("settings-erase-interrupted", flow: "settings") {
      launchCaregivers(
        mode, role: "owner", journal: journal, signedOut: true,
        extra: fixture + ["--fake-account-cleanup-failure"])
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
      press(app.buttons["settings"])
      revealSettingsErase()
      press(app.buttons["erase-phone"])
      press(confirmButton(.erase))
      let result = element("erase-phone-result")
      XCTAssertTrue(result.waitForExistence(timeout: 10))
      XCTAssertEqual(result.label, "Couldn't finish erasing this iPhone. Try again.")

      launchCaregivers(mode, role: "owner", journal: journal, signedOut: true, extra: fixture)
      press(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(element("timelineRow").waitForExistence(timeout: 10))
      press(app.tabBars.buttons["Today"])
      press(app.buttons["logDiaper"])
      press(app.buttons["Dirty"])
      assertSaved("Dirty diaper saved")
      press(app.buttons["settings"])
      revealSettingsErase()
      XCTAssertTrue(result.waitForExistence(timeout: 10))
      XCTAssertEqual(result.label, "Couldn't finish erasing this iPhone. Try again.")
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<4 where !result.isHittable { scroll.swipeUp() }
      XCTAssertTrue(result.isHittable)
    }
  }

  @MainActor
  private func unconfirmedErase(at mode: Mode) {
    let journal = UUID()
    step("settings-erase-unconfirmed", flow: "settings") {
      launchCaregivers(
        mode, role: "owner", journal: journal, extra: ["--fake-account-erase-unconfirmed"])
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverOwner").waitForExistence(timeout: 10))
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
      revealSettingsErase()
      press(app.buttons["erase-phone"])
      press(confirmButton(.erase))
      let warning = element("erase-phone-result")
      XCTAssertTrue(warning.waitForExistence(timeout: 10))
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<4 where !warning.isHittable { scroll.swipeUp() }
      XCTAssertTrue(warning.isHittable)
      XCTAssertTrue(
        warning.label.hasPrefix(
          "Erased from this iPhone. Couldn't confirm this iPhone was removed from the shared log."))
      XCTAssertTrue(warning.label.contains("Your partner can leave the log"))
      XCTAssertTrue(warning.label.hasSuffix("Ending sharing stops sync for everyone."))
    }
    step("settings-erase-unconfirmed-cleared", flow: "settings") {
      launchCaregivers(mode, role: "owner", journal: journal, signedOut: true)
      press(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(app.staticTexts["No entries yet."].waitForExistence(timeout: 10))
      XCTAssertFalse(element("timelineRow").exists)
    }
  }

  @MainActor
  private func erasePhone(at mode: Mode) {
    let journal = UUID()
    step("settings-erase-data", flow: "settings") {
      launchCaregivers(mode, role: "owner", journal: journal)
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
      press(app.buttons["settings"])
      XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
      revealSettingsErase()
    }
    exerciseDialog(
      .erase,
      canceled: {
        self.press(self.app.buttons["settingsDone"])
        self.press(self.app.tabBars.buttons["Timeline"])
        XCTAssertTrue(self.element("timelineRow").waitForExistence(timeout: 5))
        self.press(self.app.tabBars.buttons["Today"])
        self.press(self.app.buttons["settings"])
        self.revealSettingsErase()
      },
      result: {
        let success = self.element("erase-phone-result")
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        let scroll = self.app.scrollViews["settingsScroll"]
        for _ in 0..<4 where !success.isHittable { scroll.swipeUp() }
        XCTAssertEqual(success.label, "Erased from this iPhone.")
        XCTAssertTrue(success.isHittable)
      })
    step("settings-erase-cleared", flow: "settings") {
      launchCaregivers(mode, role: "owner", journal: journal, signedOut: true)
      press(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(app.staticTexts["No entries yet."].waitForExistence(timeout: 10))
      XCTAssertFalse(element("timelineRow").exists)
    }
  }

  @MainActor
  private func revealSettingsErase() {
    let erase = app.buttons["erase-phone"]
    for _ in 0..<6 where !erase.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    XCTAssertTrue(erase.isHittable)
    XCTAssertGreaterThan(erase.frame.minY, app.buttons["settingsExport"].frame.minY)
  }

  @MainActor
  private func exerciseDialog(
    _ dialog: ExitDialog, setup: () -> Void = {},
    canceled: () -> Void = {}, result: () -> Void
  ) {
    let route = dialog == .erase ? "settings-erase" : "caregiver-\(dialog.rawValue)"
    let flow = dialog == .erase ? "settings" : "caregivers"
    step("\(route)-dialog", flow: flow) {
      setup()
      press(app.buttons[dialog.trigger])
      XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
      let copy = NSPredicate(format: "label CONTAINS %@", dialog.consequence)
      let warning = app.staticTexts.matching(copy).firstMatch
      XCTAssertTrue(warning.exists)
      if dialog == .leave || dialog == .remove {
        XCTAssertTrue(warning.label.contains("Every iPhone signed in as"))
        XCTAssertTrue(warning.label.contains("Unsent entries"))
        XCTAssertTrue(warning.label.contains("won’t sync."))
      }
      XCTAssertTrue(confirmButton(dialog).exists)
    }
    step("\(route)-result", flow: flow) {
      app.buttons["Cancel"].tap()
      XCTAssertTrue(app.buttons[dialog.trigger].waitForExistence(timeout: 5))
      canceled()
      press(app.buttons[dialog.trigger])
      let action = confirmButton(dialog)
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      action.tap()
      result()
    }
  }

  @MainActor
  private func confirmButton(_ dialog: ExitDialog) -> XCUIElement {
    guard dialog == .erase else { return app.alerts.buttons[dialog.confirm] }
    let buttons = app.sheets["Erase this iPhone?"].buttons
    let action = buttons.matching(identifier: "confirm-erase-phone").firstMatch
    return action.waitForExistence(timeout: 1)
      ? action : buttons.matching(identifier: dialog.confirm).firstMatch
  }
}
