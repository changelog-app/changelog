import XCTest

extension ShippedFlowsTests {
  @MainActor
  func account(_ tour: QATour) {
    if tour.appearance == "dark" {
      tour.launch("dark", extra: ["--fake-account-signed-out"])
      signIn(tour) { try openAccount(tour) }
      return
    }
    tour.launch("light", extra: ["--fake-account-disabled"])
    tour.step("account-not-configured", audit: true) {
      try openAccount(tour)
      try requireAccountState("Sync isn't set up in this build", in: tour)
      try tour.check(
        !tour.element("accountSignIn").exists, "Sign-in offered without sync configuration")
    }

    signInFailure(tour)
    let journal = UUID()
    signInAndOut(tour, journal: journal)
    deletion(tour, journal: journal, erase: false)
    recoverLocalCleanup(tour, journal: journal, afterErase: false)
    recoverRemoteDeletion(tour, journal: journal)
    deletion(tour, journal: journal, erase: true)
    recoverLocalCleanup(tour, journal: UUID(), afterErase: true)
  }

  @MainActor
  private func signInAndOut(_ tour: QATour, journal: UUID) {
    let app = tour.app
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
    tour.step("account-settings") {
      try logWetDiaper(tour)
      try tour.press(app.buttons["settings"])
      try tour.require(app.staticTexts["Account and sharing"])
      try tour.require(app.buttons["settingsCaregivers"])
      try tour.require(app.buttons["settingsAccount"])
    }
    tour.step("account-caregivers") {
      try tour.pressSettingsAction("settingsCaregivers")
      try tour.require(app.navigationBars["Caregivers"])
    }
    signIn(tour) {
      try tour.press(app.navigationBars["Caregivers"].buttons.firstMatch)
      try tour.pressSettingsAction("settingsAccount")
    }
    tour.step("account-diagnostics", audit: true) {
      try tour.press(app.navigationBars["Account"].buttons.firstMatch)
      // Reopening Settings must retain the session created on the Account page.
      try tour.press(app.buttons["settingsDone"])
      try tour.press(app.buttons["settings"])
      let row = tour.element("diagnosticsAccount")
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<8 where !row.isHittable { scroll.swipeUp() }
      try tour.require(row)
      try tour.check(row.isHittable && row.label == "Account", "Account row missing from About")
      try tour.check(
        row.value as? String == "Signed in with Apple", "Diagnostics account state incorrect")
    }
    tour.step("account-sign-out") {
      try tour.press(app.buttons["settingsDone"])
      try openAccount(tour)
      try pressControl("accountSignOut", in: tour)
      try requireAccountState("Not signed in", in: tour)
      try requireResult("Signed out. Your journal is still on this iPhone.", in: tour)
      tour.preserveEvidence()
      tour.relaunch()
      tour.app.showEntries()
      try tour.require(tour.row("Diaper, wet"))
    }
  }

  @MainActor
  private func signIn(_ tour: QATour, open: () throws -> Void) {
    tour.step("account-signed-out", audit: true) {
      try open()
      try requireAccountState("Not signed in", in: tour)
      try tour.require(tour.app.staticTexts["What an account does"])
    }
    tour.step("account-signed-in", audit: true) {
      try pressControl("accountSignIn", in: tour)
      try requireAccountState("Signed in with Apple", in: tour)
      try tour.require(tour.app.buttons["accountSignOut"])
      try tour.require(tour.app.buttons["accountDelete"])
    }
  }

  @MainActor
  private func signInFailure(_ tour: QATour) {
    tour.launch("light", extra: ["--fake-account-signed-out", "--fake-account-sign-in-failure"])
    tour.step("account-signing-in") {
      try openAccount(tour)
      try pressControl("accountSignIn", in: tour)
      try requireLabel("accountBusy", "Signing in", in: tour)
    }
    tour.step("account-sign-in-failed", audit: true) {
      try requireResult("Couldn't sign in. Try again.", in: tour)
      try requireAccountState("Not signed in", in: tour)
    }
  }
}

extension ShippedFlowsTests {
  @MainActor
  private func recoverRemoteDeletion(_ tour: QATour, journal: UUID) {
    tour.launch(
      "light", journal: journal,
      extra: ["--fake-account-delete-failure", "--fake-account-slow-delete"])
    tour.step("account-deleting") {
      try openAccount(tour)
      try pressControl("accountDelete", in: tour)
      try pressControl("eraseThisIPhone", in: tour)
      try pressControl("confirmAccountDelete", in: tour)
      try requireLabel("accountBusy", "Deleting your account", in: tour)
    }
    tour.step("account-deletion-interrupted") {
      try requireAccountState("Deletion not confirmed", in: tour)
      try requireResult("Couldn't finish deleting your account. Try again.", in: tour)
    }
    verifyRecoveryWithoutOwner(tour, journal: journal)
    retryRemoteDeletion(tour, journal: journal)
  }

  @MainActor
  private func verifyRecoveryWithoutOwner(_ tour: QATour, journal: UUID) {
    let app = tour.app
    // Same persisted request across launches. A different project cannot resolve it;
    // a signed-out session can only choose local cleanup; only its owner can retry.
    tour.launch("light", journal: journal, extra: ["--fake-account-recovery-unavailable"])
    tour.step("account-unavailable", audit: true) {
      try openAccount(tour)
      try requireAccountState("Can't verify the deletion request", in: tour)
      for id in ["retryAccountDelete", "accountKeepJournals", "accountLocalErase"] {
        try tour.check(!app.buttons[id].exists, "Offered \(id) for a different project")
      }
    }
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
    tour.step("account-recovery-unconfirmed", audit: true) {
      try openAccount(tour)
      try requireAccountState("Deletion not confirmed", in: tour)
      try tour.require(app.buttons["accountKeepJournals"])
      try tour.check(!app.buttons["retryAccountDelete"].exists, "Offered Retry while signed out")
    }
    tour.step("account-local-erase-sheet", audit: true) {
      try pressControl("accountLocalErase", in: tour)
      try tour.require(app.navigationBars["Erase journal?"])
      try tour.require(app.buttons["confirmLocalErase"])
    }
  }

  @MainActor
  private func retryRemoteDeletion(_ tour: QATour, journal: UUID) {
    let app = tour.app
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-in"])
    tour.step("account-recovery-retry", audit: true) {
      try openAccount(tour)
      try requireAccountState("Deletion not confirmed", in: tour)
      try tour.require(app.buttons["recoverySignOut"])
      try tour.require(app.buttons["retryAccountDelete"])
      tour.preserveEvidence()
      try pressControl("retryAccountDelete", in: tour)
      try tour.check(
        app.switches["eraseThisIPhone"].value as? String == "0", "Retry preselected erase")
      try pressControl("confirmAccountDelete", in: tour)
      try requireResult("Account deleted. No journal entries were erased in this step.", in: tour)
      try requireAccountState("Not signed in", in: tour)
      tour.relaunch()
      tour.app.showEntries()
      try tour.require(tour.row("Diaper, wet"))
    }
  }

  @MainActor
  private func recoverLocalCleanup(_ tour: QATour, journal: UUID, afterErase: Bool) {
    let app = tour.app
    let failure = afterErase ? "--fake-account-logout-failure" : "--fake-account-cleanup-failure"
    tour.launch("light", journal: journal, extra: [failure])
    let step = afterErase ? "account-recover-after-erase" : "account-recover-local-cleanup"
    tour.step(step, audit: true) {
      if afterErase { try logWetDiaper(tour) }
      tour.app.showEntries()
      try tour.require(tour.row("Diaper, wet"))
      try tour.press(tour.tab("Today"))
      try openAccount(tour)
      try pressControl("accountDelete", in: tour)
      try pressControl("eraseThisIPhone", in: tour)
      try pressControl("confirmAccountDelete", in: tour)
      try requireAccountState("Account deleted", in: tour)

      let session = afterErase ? "--fake-account-signed-in" : "--fake-account-signed-out"
      tour.launch("light", journal: journal, extra: [session])
      tour.app.showEntries()
      if afterErase {
        try requireEmptyTimeline(tour)
      } else {
        try tour.require(tour.row("Diaper, wet"))
      }
      try tour.press(tour.tab("Today"))
      try openAccount(tour)
      try requireAccountState("Account deleted", in: tour)
      try tour.check(
        !app.buttons["retryAccountDelete"].exists, "Remote retry offered after confirmed deletion")
      try requireLabel("accountKeepJournals", "Clear account data", in: tour)
      try tour.require(app.staticTexts["This step does not erase or restore journal entries."])
      tour.preserveEvidence()
      try pressControl("accountLocalErase", in: tour)
      try tour.press(app.buttons["cancelLocalErase"])
      try requireAccountState("Account deleted", in: tour)
      try pressControl("accountKeepJournals", in: tour)
      try requireAccountState("Not signed in", in: tour)
      try requireResult(
        "Account data cleared. No journal entries were erased in this step.", in: tour)

      tour.relaunch()
      tour.app.showEntries()
      if afterErase {
        try requireEmptyTimeline(tour)
      } else {
        try tour.require(tour.row("Diaper, wet"))
      }
    }
  }

  @MainActor
  private func deletion(_ tour: QATour, journal: UUID, erase: Bool) {
    let app = tour.app
    tour.launch("light", journal: journal, extra: ["--fake-account-signed-in"])
    tour.step(erase ? "account-erase-confirmation" : "account-delete-confirmation", audit: true) {
      try openAccount(tour)
      try pressControl("accountDelete", in: tour)
      let toggle = app.switches["eraseThisIPhone"]
      try tour.require(toggle)
      try tour.check(toggle.value as? String == "0", "Local erase not off by default")
      let confirm = app.buttons["confirmAccountDelete"]
      try tour.require(confirm)
      try tour.check(confirm.label == "Delete account", "Wrong account deletion label")
      try tour.check(confirm.isHittable, "Delete account confirmation not hittable")
      if erase {
        try pressControl("eraseThisIPhone", in: tour)
        try tour.check(toggle.value as? String == "1", "Local erase not selected")
      }
      try requireLabel(
        "confirmAccountDelete", erase ? "Delete account and erase journal" : "Delete account",
        in: tour)
    }
    if !erase {
      tour.step("account-delete-cancel") {
        try tour.press(app.buttons["cancelAccountDelete"])
        try requireAccountState("Signed in with Apple", in: tour)
        tour.relaunch()
        tour.app.showEntries()
        try tour.require(tour.row("Diaper, wet"))
        try tour.press(tour.tab("Today"))
        try openAccount(tour)
      }
    }
    tour.step(erase ? "account-journal-erased" : "account-journal-kept") {
      if !erase { try pressControl("accountDelete", in: tour) }
      try pressControl("confirmAccountDelete", in: tour)
      try requireDeleted(erased: erase, in: tour)
      tour.preserveEvidence()
      // Reopen the same isolated journal so an in-memory reset cannot pass as erasure.
      tour.launch("light", journal: journal, extra: ["--fake-account-signed-out"])
      if erase { app.leaveFirstRun() }
      tour.app.showEntries()
      if erase {
        try requireEmptyTimeline(tour)
      } else {
        try tour.require(tour.row("Diaper, wet"))
      }
    }
  }

  @MainActor
  private func requireDeleted(erased: Bool, in tour: QATour) throws {
    if erased {
      // The erased iPhone starts over at the introduction's first page.
      try tour.require(tour.element("firstRunHeading"))
      try tour.require(tour.app.buttons["accountSignIn"])
    } else {
      try requireAccountState("Not signed in", in: tour)
      try requireResult("Account deleted. Your journal is still on this iPhone.", in: tour)
    }
  }

  @MainActor
  private func requireEmptyTimeline(_ tour: QATour) throws {
    try tour.require(tour.app.staticTexts[XCUIApplication.emptyLog])
    try tour.check(tour.rows("").count == 0, "Entries survived local erase")
  }

  @MainActor
  private func logWetDiaper(_ tour: QATour) throws {
    try tour.press(tour.app.buttons["logDiaper"])
    tour.app.saveDiaper("Wet")
    try tour.require(tour.banner("Wet diaper saved"))
  }

  @MainActor
  private func openAccount(_ tour: QATour) throws {
    try tour.press(tour.app.buttons["settings"])
    try tour.pressSettingsAction("settingsAccount")
  }

  @MainActor
  private func pressControl(_ id: String, in tour: QATour) throws {
    let control = tour.element(id)
    let scroll = tour.app.scrollViews.firstMatch
    for _ in 0..<5 where !control.isHittable { scroll.swipeUp() }
    try tour.press(control)
  }

  @MainActor
  private func requireResult(_ result: String, in tour: QATour) throws {
    try requireLabel("accountResult", result, in: tour)
  }

  @MainActor
  private func requireAccountState(_ state: String, in tour: QATour) throws {
    try requireLabel("accountStatus", state, in: tour)
  }

  @MainActor
  private func requireLabel(_ id: String, _ label: String, in tour: QATour) throws {
    let status = tour.app.descendants(matching: .any).matching(identifier: id)
      .matching(NSPredicate(format: "label == %@", label)).firstMatch
    try tour.require(status)
  }
}
