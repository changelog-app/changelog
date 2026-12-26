import XCTest

extension ShippedFlowsTests {
  /// Pull requests that touch widgets run only these tour steps (ci-ios.sh screens). The tour records a failed step;
  /// here it turns the shard red.
  @MainActor
  func testRedactedWidgetsHidePrivateSpeech() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(env["WIDGET_FACES"] == "1", "The tour runs these steps itself.")
    XCTAssertNotNil(env["QA_TOUR_DIR"], "Without it the tour skips")
    let tour = try QATour()
    redactedWidgetFaces(tour)
    try tour.finish()
    XCTAssertEqual(tour.failures, [])
  }
}
