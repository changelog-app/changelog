import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertPumpBannerClearance(_ app: XCUIApplication) throws {
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForExistence(timeout: 10))
    let tree = try app.snapshot()
    let banner = snapshotNode(tree) {
      $0.identifier == "savedBanner" && $0.label == "Pump saved on this iPhone"
    }
    XCTAssertNotNil(banner, "Pump-stop banner disappeared before the clearance check")
    let scrollFrame = try XCTUnwrap(snapshotNode(tree) { $0.elementType == .scrollView }?.frame)
    let viewport = scrollFrame.intersection(tree.frame)
    let trayFrame = try XCTUnwrap(snapshotNode(tree) { $0.identifier == "logTray" }?.frame)
    let estimateFrame = try XCTUnwrap(
      snapshotNode(tree) { $0.identifier == "nextFeedEstimate" }?.frame)
    XCTAssertFalse(trayFrame.isEmpty)
    XCTAssertFalse(estimateFrame.isEmpty)
    XCTAssertTrue(viewport.contains(estimateFrame))
    XCTAssertLessThanOrEqual(estimateFrame.maxY + 12, trayFrame.minY + 1)
  }
}
