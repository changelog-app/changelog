import UIKit
import XCTest

extension QuickLogScreenshotTests {
  static let contentSizeArgument = "-UIPreferredContentSizeCategoryName"

  @MainActor
  func relaunchAtAX5(_ app: XCUIApplication) {
    app.terminate()
    app.launchArguments += [
      Self.contentSizeArgument,
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
  }

  @MainActor
  func assertPinned(_ app: XCUIApplication, _ ids: String...) {
    for id in ids {
      let buttons = app.buttons.matching(identifier: id)
      XCTAssertEqual(buttons.count, 1, id)
      XCTAssertTrue(buttons.firstMatch.isHittable, id)
      let frame = buttons.firstMatch.frame
      XCTAssertGreaterThanOrEqual(frame.width, 44, id)
      XCTAssertGreaterThanOrEqual(frame.height, 44, id)
      XCTAssertLessThanOrEqual(frame.maxY, app.tabBars.firstMatch.frame.minY, id)
    }
  }

  @MainActor
  func dockTop(_ app: XCUIApplication) -> CGFloat {
    let tray = element("pinnedTray", in: app)
    return tray.exists ? tray.frame.minY : app.tabBars.firstMatch.frame.minY
  }
}
