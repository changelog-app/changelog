import XCTest

extension ShippedFlowsTests {
  @MainActor
  func account(_ tour: QATour) {
    let app = tour.app
    tour.launch("light", extra: ["--fake-account-disabled"])
    tour.step("account-unavailable", audit: true) {
      try openAccount(tour)
      try requireAccountState("Sync isn't set up in this build", in: tour)
      try tour.check(
        !tour.element("accountSignIn").exists, "Sign-in offered without sync configuration")
    }

    let journal = UUID()
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
    tour.step("account-more") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Wet"])
      try tour.require(tour.banner("Wet diaper saved on this iPhone"))
      try tour.press(tour.tab("More"))
      for id in ["moreCaregivers", "moreAccount", "moreDiagnostics"] {
        try tour.require(app.buttons[id])
      }
    }
    tour.step("account-caregivers") {
      try tour.press(app.buttons["moreCaregivers"])
      try tour.require(app.navigationBars["Caregivers"])
    }
    tour.step("account-sign-in", audit: true) {
      try tour.press(app.navigationBars["Caregivers"].buttons.firstMatch)
      try tour.press(app.buttons["moreAccount"])
      try requireAccountState("Not signed in", in: tour)
      try tour.press(tour.element("accountSignIn"))
      try requireAccountState("Signed in with Apple", in: tour)
    }
    tour.step("account-diagnostics", audit: true) {
      try tour.press(app.navigationBars["Account"].buttons.firstMatch)
      try tour.press(app.buttons["moreDiagnostics"])
      let row = tour.element("diagnosticsAccount")
      try tour.require(row)
      try tour.check(row.label == "Account", "Account row missing from Diagnostics")
      try tour.check(
        row.value as? String == "Signed in with Apple", "Diagnostics account state incorrect")
    }
    tour.step("account-sign-out") {
      try tour.press(app.navigationBars["Diagnostics"].buttons.firstMatch)
      try tour.press(app.buttons["moreAccount"])
      try tour.press(app.buttons["accountSignOut"])
      try requireAccountState("Not signed in", in: tour)
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Diaper, wet"))
    }
    deletion(tour, journal: journal, erase: false)
    recoverLocalCleanup(tour, journal: journal)
    deletion(tour, journal: journal, erase: true)
  }

  @MainActor
  private func recoverLocalCleanup(_ tour: QATour, journal: UUID) {
    let app = tour.app
    tour.launch("light", journal: journal, extra: ["--fake-account-cleanup-failure"])
    tour.step("account-recover-local-cleanup", audit: true) {
      try openAccount(tour)
      try tour.press(app.buttons["accountDelete"])
      try tour.press(app.switches["eraseThisIPhone"])
      try tour.press(app.buttons["confirmAccountDelete"])
      try requireAccountState("Local cleanup pending", in: tour)

      tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
      try openAccount(tour)
      try requireAccountState("Local cleanup pending", in: tour)
      try tour.check(
        !app.buttons["retryAccountDelete"].exists, "Remote retry offered after confirmed deletion")
      try tour.require(app.buttons["accountKeepJournals"])
      tour.preserveEvidence()
      try tour.press(app.buttons["accountLocalErase"])
      try tour.press(app.buttons["cancelLocalErase"])
      try requireAccountState("Local cleanup pending", in: tour)
      try tour.press(app.buttons["accountKeepJournals"])
      try requireAccountState("Not signed in", in: tour)
      let result = tour.element("accountResult")
      try tour.require(result)
      try tour.check(
        result.label == "Account data cleared. No journal entries were erased in this step.",
        "Local recovery reported the wrong result")

      tour.relaunch()
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Diaper, wet"))
    }
  }

  @MainActor
  private func deletion(_ tour: QATour, journal: UUID, erase: Bool) {
    let app = tour.app
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-in"])
    tour.step(erase ? "account-erase-confirmation" : "account-delete-confirmation", audit: true) {
      try openAccount(tour)
      try tour.press(app.buttons["accountDelete"])
      let toggle = app.switches["eraseThisIPhone"]
      try tour.require(toggle)
      try tour.check(toggle.value as? String == "0", "Local erase not off by default")
      let confirm = app.buttons["confirmAccountDelete"]
      try tour.require(confirm)
      try tour.check(confirm.label == "Delete account", "Wrong account deletion label")
      try tour.check(confirm.isHittable, "Delete account confirmation not hittable")
      if erase {
        try tour.press(toggle)
        try tour.check(toggle.value as? String == "1", "Local erase not selected")
      }
    }
    if !erase {
      tour.step("account-delete-cancel") {
        try tour.press(app.buttons["cancelAccountDelete"])
        try requireAccountState("Signed in with Apple", in: tour)
      }
    }
    tour.step(erase ? "account-journal-erased" : "account-journal-kept") {
      if !erase { try tour.press(app.buttons["accountDelete"]) }
      try tour.press(app.buttons["confirmAccountDelete"])
      try requireAccountState("Not signed in", in: tour)
      // Reopen the same isolated journal so an in-memory reset cannot pass as erasure.
      tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
      try tour.press(tour.tab("Timeline"))
      if erase {
        try tour.require(app.staticTexts["No entries yet."])
        try tour.check(tour.rows("").count == 0, "Entries survived local erase")
      } else {
        try tour.require(tour.row("Diaper, wet"))
      }
    }
  }

  @MainActor
  private func openAccount(_ tour: QATour) throws {
    try tour.press(tour.tab("More"))
    try tour.press(tour.app.buttons["moreAccount"])
  }

  @MainActor
  private func requireAccountState(_ state: String, in tour: QATour) throws {
    let status = tour.app.descendants(matching: .any).matching(identifier: "accountStatus")
      .matching(NSPredicate(format: "label == %@", state)).firstMatch
    try tour.require(status)
  }
}
