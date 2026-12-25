import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testSyncSurfacesLight() throws {
    try captureSyncSurfaces(.light, ax5: false)
    try captureSyncSurfaces(.light, ax5: true)
  }

  @MainActor
  func testSyncSurfacesDark() throws {
    try captureSyncSurfaces(.dark, ax5: false)
    try captureSyncSurfaces(.dark, ax5: true)
  }

  @MainActor
  private func captureSyncSurfaces(_ palette: Palette, ax5: Bool) throws {
    let variant = ax5 ? "\(palette.rawValue)-ax5" : palette.rawValue
    var flags = ["-qaSeedSharingPeer", "YES", "-qaSyncOutage", "YES", "-qaSyncOffline", "YES"]
    if ax5 {
      flags += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    let app = try openCaregivers(palette, role: "owner", extra: flags)
    defer { app.terminate() }
    if ax5 {
      let probe = app.descendants(matching: .any).matching(identifier: "qaProbe")
        .matching(NSPredicate(format: "value CONTAINS %@", "ax5=true")).firstMatch
      XCTAssertTrue(probe.waitForExistence(timeout: Self.busyTimeout))
    }
    for id in ["caregiverCreate", "caregiverSubmit"] {
      let button = app.buttons[id]
      revealSyncControl(button, in: app)
      tapWhenEnabled(button)
    }
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsDone"])
    assertSyncIcon(offline: true, in: app)
    choose(app.buttons["Wet"], from: app.buttons["logDiaper"])
    XCTAssertTrue(
      app.staticTexts.matching(identifier: "savedBanner")
        .matching(NSPredicate(format: "label == %@", "Wet diaper saved"))
        .firstMatch.waitForExistence(timeout: Self.busyTimeout))

    try captureSyncViews(offline: true, in: app, palette: palette, variant: variant)
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsDone"])
    retryFromOfflineIcon(in: app)
    try captureSyncViews(offline: false, in: app, palette: palette, variant: variant)
  }

  @MainActor
  private func retryFromOfflineIcon(in app: XCUIApplication) {
    let icon = app.buttons["offlineSync"]
    tapWhenEnabled(icon)
    let caregivers = app.navigationBars["Caregivers"]
    XCTAssertTrue(caregivers.waitForExistence(timeout: Self.busyTimeout))

    let retry = app.buttons["caregiverRetrySync"]
    revealSyncControl(retry, in: app)
    tapWhenEnabled(retry)
    _ = healthySharingRow("Shared with Sage", in: app)
    XCTAssertTrue(caregivers.exists)
    tapWhenEnabled(caregivers.buttons.firstMatch)
    XCTAssertTrue(caregivers.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["logDiaper"].waitForExistence(timeout: Self.busyTimeout))
    assertSyncIcon(offline: false, in: app)
  }

  @MainActor
  private func captureSyncViews(
    offline: Bool, in app: XCUIApplication, palette: Palette, variant: String
  ) throws {
    let prefix = "sync-\(variant)-\(offline ? "offline" : "online")"
    assertSyncIcon(offline: offline, in: app)
    let today = app.scrollViews.firstMatch
    add(try capture(app, scroll: today, named: "\(prefix)-today", palette: palette))

    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    assertSyncIcon(offline: offline, in: app)
    let row = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Diaper, wet")).firstMatch
    revealSyncControl(row, in: app)
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout))
    let unsent = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "value CONTAINS %@", "Not synced yet")).firstMatch
    if offline {
      XCTAssertTrue(unsent.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertTrue(unsent.isHittable)
    } else {
      XCTAssertTrue(unsent.waitForNonExistence(timeout: Self.busyTimeout))
    }
    let timeline = app.scrollViews.firstMatch
    add(try capture(app, scroll: timeline, named: "\(prefix)-timeline", palette: palette))

    tapWhenEnabled(app.tabBars.buttons["Today"])
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.buttons["settingsCaregivers"]
    add(try captureRow(settings, in: app, name: "\(prefix)-settings", palette: palette))
    if offline {
      try assertOfflineDetail(settings)
      XCTAssertTrue(app.buttons["caregiverRetrySync"].exists)
    } else {
      XCTAssertEqual(settings.value as? String, "Shared with Sage")
      XCTAssertFalse(app.buttons["caregiverRetrySync"].exists)
    }
    tapWhenEnabled(settings)
    let status =
      offline
      ? app.buttons["caregiverSyncStatus"] : healthySharingRow("Shared with Sage", in: app)
    if offline { try assertOfflineDetail(status) }
    add(try captureRow(status, in: app, name: "\(prefix)-caregivers", palette: palette))
  }

  @MainActor
  private func assertOfflineDetail(_ row: XCUIElement) throws {
    let value = try XCTUnwrap(row.value as? String)
    XCTAssertTrue(value.contains("Offline"), value)
    XCTAssertTrue(value.contains("Last synced: Never"), value)
    XCTAssertTrue(value.contains("1 entry waiting"), value)
  }

  @MainActor
  private func assertSyncIcon(offline: Bool, in app: XCUIApplication) {
    let icons = app.buttons.matching(identifier: "offlineSync")
    if offline {
      let icon = icons.firstMatch
      waitForLabel(icon, "Offline, newer entries may be missing", in: app)
      XCTAssertEqual(icons.count, 1)
      XCTAssertTrue(icon.isHittable)
      XCTAssertGreaterThanOrEqual(icon.frame.width, 44)
      XCTAssertGreaterThanOrEqual(icon.frame.height, 44)
    } else {
      XCTAssertTrue(icons.firstMatch.waitForNonExistence(timeout: Self.busyTimeout))
    }
  }

  @MainActor
  private func revealSyncControl(_ control: XCUIElement, in app: XCUIApplication) {
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<6 where !control.isHittable { drag(scroll, from: 0.72, to: 0.45) }
  }

  @MainActor
  func healthySharingRow(_ relationship: String, in app: XCUIApplication) -> XCUIElement {
    let row = element("caregiverSharingStatus", in: app)
    waitForLabel(row, relationship, in: app)
    XCTAssertTrue((row.value as? String ?? "").isEmpty)
    XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
    return row
  }
}
