import UIKit
import XCTest

extension ShippedFlowsTests {
  @MainActor
  func testPrivacyPixelsRejectVisibleContent() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 246.0 / 255, green: 235.0 / 255, blue: 217.0 / 255, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    XCTAssertTrue(try QATour.isLightCover(XCTUnwrap(context.makeImage())))

    context.setFillColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 4, y: 4, width: 1, height: 1))
    XCTAssertFalse(try QATour.isLightCover(XCTUnwrap(context.makeImage())))
  }

  @MainActor
  func privacy(_ tour: QATour) {
    for id in ["privacy-today", "privacy-bottle"] {
      tour.launch("light")
      tour.step(id, capture: false) {
        let bottle = tour.app.buttons["logBottle"]
        try tour.press(bottle)
        try tour.press(tour.app.buttons["Formula"])
        try tour.press(tour.app.buttons["amountChip120"])
        let save = tour.app.buttons["saveBottle"]
        if id == "privacy-bottle" {
          try tour.require(save)
        } else {
          try tour.press(save)
          try tour.require(tour.banner("Bottle saved"))
        }
        try tour.checkInactiveCover()
      }
    }
  }
}
