import UIKit
import XCTest

@MainActor
extension WidgetScreenshotTests {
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

  /// The approved Clay boards' order: Care times large, medium, small, then Quick log small, medium (#686). In-app
  /// faces: the Home Screen adds its wallpaper and edge line.
  func addClayBoards() {
    for state in ["idle", "running"] {
      for mode in ["light", "dark"] {
        let faces = clayFaces["\(state)-\(mode)"] ?? []
        guard faces.count == 5 else {
          XCTFail("\(state)-\(mode): \(faces.count) of 5 faces")
          continue
        }
        let column = [faces[2], faces[1], faces[0], faces[3], faces[4]]
        let gap: CGFloat = 16
        let size = CGSize(
          width: faces[2].size.width + 2 * gap,
          height: column.map(\.size.height).reduce(gap) { $0 + $1 + gap })
        let board = UIGraphicsImageRenderer(size: size).image { context in
          UIColor(white: 0.5, alpha: 1).setFill()
          context.fill(CGRect(origin: .zero, size: size))
          var top = gap
          for face in column {
            face.draw(at: CGPoint(x: gap, y: top))
            top += face.size.height + gap
          }
        }
        let attachment = XCTAttachment(image: board)
        attachment.name = "widget-home-clay-\(state)-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
  }
}
