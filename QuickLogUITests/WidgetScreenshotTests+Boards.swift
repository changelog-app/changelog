import UIKit
import XCTest

@MainActor
extension WidgetScreenshotTests {
  func captureRedactedHomeFaces(in app: XCUIApplication, mode: String) {
    let redactedCases = [
      (widgetFaceArguments("running", mode: mode), "face", [HomeSize.large]),
      (quickLogFaceArguments(.both, mode: mode), "quick-log", [.small, .medium]),
    ]
    for (arguments, source, sizes) in redactedCases {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + arguments + ["-qaWidgetHomePrivacy", "YES"]
      app.launch()
      for size in sizes {
        let face = element("widget-\(size.rawValue)", in: app)
        XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
        let attachment = XCTAttachment(screenshot: face.screenshot())
        attachment.name = "widget-\(source)-\(size.rawValue)-redacted-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
  }

  func captureQuickLogBoards(in app: XCUIApplication) {
    for mode in ["light", "dark"] {
      var images: [UIImage] = []
      for page in QuickLogBoardPage.allCases {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + boardArguments(page, mode: mode)
        app.launch()
        let board = element("quick-log-board-\(page.rawValue)", in: app)
        guard board.waitForExistence(timeout: Self.busyTimeout) else {
          XCTFail("Missing Quick log board: \(page.rawValue)")
          return
        }
        XCTAssertNoThrow(try verifyQuickLogBoard(page, in: board))
        images.append(board.screenshot().image)
      }
      let size = CGSize(
        width: images.map(\.size.width).max() ?? 0, height: images.map(\.size.height).reduce(0, +))
      let board = UIGraphicsImageRenderer(size: size).image { _ in
        var top: CGFloat = 0
        for image in images {
          image.draw(at: CGPoint(x: 0, y: top))
          top += image.size.height
        }
      }
      let attachment = XCTAttachment(image: board)
      attachment.name = "widget-quick-log-board-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }
}
