import XCTest

extension QATourTests {
  @MainActor
  func cameraPermission(at mode: Mode) {
    for (state, id) in [
      ("explain", "caregiverCameraContinue"), ("denied", "caregiverCameraSettings"),
    ] {
      launchCaregivers(mode, role: "join", extra: ["-qaCamera", state])
      step("caregiver-camera-\(state)", flow: "caregivers") {
        openCaregivers()
        press(app.buttons["caregiverJoin"])
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(button.isHittable)
        let sheet = app.navigationBars["Scan invite"].frame
        let frame = button.frame
        XCTAssertEqual(frame.minX - sheet.minX, 16, accuracy: 1)
        XCTAssertEqual(sheet.maxX - frame.maxX, 16, accuracy: 1)
        XCTAssertGreaterThanOrEqual(frame.height, 60)
      }
    }
  }

  @MainActor
  func ownerInvite(mode: Mode) {
    let quickExpiry = mode == .dark
    launchCaregivers(
      mode, role: "owner", signedOut: true, extra: quickExpiry ? ["-qaInviteExpires", "YES"] : [])
    if mode == .ax5 {
      step("caregiver-switch", flow: "caregivers") {
        press(app.buttons["settings"])
        let toggle = app.switches["settingsSyncSwitch"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        press(toggle)
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        press(element("accountSignIn"))
        XCTAssertTrue(app.navigationBars["Caregivers"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["caregiverJoin"].exists)
      }
    }
    step("caregiver-create", flow: "caregivers") {
      if mode != .ax5 { openCaregivers() }
      press(app.buttons["caregiverCreate"])
      if mode != .ax5 { press(element("accountSignIn")) }
      let name = app.textFields["caregiverName"]
      XCTAssertTrue(name.waitForExistence(timeout: 5))
      XCTAssertTrue(
        element("caregiverUpload").label.contains("existing and new entries will upload"))
      replace(name, with: "Sample")
      name.typeText("\n")
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverOwner").waitForExistence(timeout: 5))
      let owner = element("caregiverMemberSelf")
      XCTAssertTrue(owner.waitForExistence(timeout: 5))
      XCTAssertEqual(owner.label, "Sample (You), Owner")
      XCTAssertFalse(app.buttons["caregiverRemove"].exists)
    }
    showInvite(quickExpiry: quickExpiry)
  }

  @MainActor
  private func showInvite(quickExpiry: Bool) {
    step("caregiver-disclosure", flow: "caregivers") {
      press(app.buttons["caregiverInvite"])
      XCTAssertTrue(element("caregiverDisclosure").label.contains("read this log immediately"))
      XCTAssertTrue(app.buttons["caregiverShowCode"].exists)
      XCTAssertFalse(element("caregiverQR").exists)
    }
    if quickExpiry {
      step("caregiver-expired", flow: "caregivers") {
        press(app.buttons["caregiverShowCode"])
        XCTAssertTrue(element("caregiverExpired").waitForExistence(timeout: 10))
        XCTAssertFalse(element("caregiverQR").exists)
        XCTAssertEqual(app.buttons["caregiverNewCode"].label, "Show a new code")
      }
    }
    step("caregiver-invite", flow: "caregivers") {
      press(app.buttons[quickExpiry ? "caregiverNewCode" : "caregiverShowCode"])
      let codeImage = element("caregiverQR")
      XCTAssertTrue(codeImage.waitForExistence(timeout: 5))
      XCTAssertTrue(codeImage.label.contains("expires"), "Invite missing spoken expiry")
      XCTAssertFalse(codeImage.label.contains("DEMO"))
    }
    step("caregiver-member-joined", flow: "caregivers") {
      let remove = app.buttons["caregiverRemove"]
      XCTAssertTrue(remove.waitForExistence(timeout: 15))
      XCTAssertEqual(remove.label, "Remove Partner")
      XCTAssertFalse(element("caregiverQR").exists)
      XCTAssertTrue(app.buttons["caregiverInvite"].exists)
    }
  }

  @MainActor
  func scanAgain(_ mode: Mode) {
    launchCaregivers(mode, role: "join", extra: ["-qaInvalidScan", "YES"])
    step("caregiver-invalid", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      XCTAssertTrue(app.buttons["caregiverScanAgain"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["caregiverSubmit"].exists)
    }
    step("caregiver-scan-again", flow: "caregivers") {
      press(app.buttons["caregiverScanAgain"])
      press(app.buttons["caregiverFakeScan"])
      XCTAssertTrue(app.textFields["caregiverName"].waitForExistence(timeout: 5))
      press(app.buttons["caregiverSubmit"])
      requireJoinChoice()
      let archive = app.buttons["caregiverArchive"]
      for _ in 0..<5 where !archive.isHittable { app.scrollViews.firstMatch.swipeUp() }
      XCTAssertTrue(archive.isHittable)
    }
  }
}
