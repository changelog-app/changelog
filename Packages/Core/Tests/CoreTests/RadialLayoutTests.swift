import Foundation
import Testing

@testable import Core

#if canImport(CoreGraphics)
  import CoreGraphics
#endif

struct RadialLayoutTests {
  private let safeFrame = CGRect(x: 8, y: 104, width: 386, height: 684)

  @Test(arguments: [
    (180.0, 156.0, 34.0, 8.0...114.0),
    (180.0, 24.0, 34.0, 66.0...172.0),
    (180.0, 90.0, 34.0, 8.0...48.0),
    (220.0, 110.0, 48.0, 8.0...54.0),
  ])
  func heldLabelLane(width: Double, hubX: Double, radius: Double, expected: ClosedRange<Double>) {
    let lane = RadialLayout.heldLabelLane(
      faceWidth: width, hubX: hubX, hubRadius: radius, inset: 8)
    #expect(lane == CGFloat(expected.lowerBound)...CGFloat(expected.upperBound))
  }

  @Test func noHeldLabelLaneWhenHubCoversFace() {
    #expect(RadialLayout.heldLabelLane(faceWidth: 60, hubX: 30, hubRadius: 34, inset: 8) == nil)
    #expect(RadialLayout.heldLabelLane(faceWidth: 180, hubX: 90, hubRadius: 48, inset: 8) == nil)
  }

  @Test(arguments: [(104, 722, 3), (298, 722, 4), (104, 765, 3), (298, 765, 3), (201, 765, 3)])
  func dockedFansFitAndKeepScreenOrder(originX: Int, originY: Int, count: Int) throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: originX, y: originY), safeFrame: safeFrame, count: count,
        accessibility: false, stop: false))
    #expect(!layout.opensDown)
    #expect(layout.primary.count == count)
    #expect(layout.primary.allSatisfy { $0.width == (count == 4 ? 38 : 46) })
    #expect(layout.secondary.count == count)
    expectBand(layout.primary, in: layout, radius: 98)
    for fan in layout.secondary {
      #expect(fan.count == 3)
      #expect(fan.allSatisfy { $0.width == 32 })
      expectBand(fan, in: layout, radius: 152)
    }
  }

  @Test func accessibilityFanNearTopOpensDownAndFits() throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: 201, y: 144), safeFrame: safeFrame, count: 3, accessibility: true,
        stop: false))
    #expect(layout.opensDown)
    #expect(layout.primary.map(\.angle) == [-136, -90, -44])
    expectBand(layout.primary, in: layout, radius: 98)
    for fan in layout.secondary {
      expectBand(fan, in: layout, radius: 152)
    }
    #expect(hit(layout, radius: 47, angle: -90).hub)
    #expect(hit(layout, radius: 49, angle: -90).primary == 1)
    #expect(!hit(layout, radius: 161, angle: -90).outer)
    #expect(hit(layout, radius: 162, angle: -90).outer)
  }

  @Test(arguments: [
    (22, 125, false, true), (9, 139, false, false), (9, 150, true, false),
    (227, 665, false, false), (227, 665, true, false),
  ])
  func multilineTimeLabelsFitNearScreenEdge(
    originX: Int, originY: Int, accessibility: Bool, stop: Bool
  ) throws {
    let origin = CGPoint(x: originX, y: originY)
    let layout = try #require(
      RadialLayout(
        origin: origin, safeFrame: safeFrame, count: 3, accessibility: accessibility, stop: stop))
    let radius: CGFloat = stop ? 66 : 120
    let halfWidth: CGFloat = (stop ? 29 : 27) * layout.scale
    let halfHeight: CGFloat = (stop ? 23 : 22) * layout.scale
    for fan in stop ? [layout.primary] : layout.secondary {
      let labels = fan.map { segment in
        let center = RadialLayout.point(origin, radius * layout.scale, segment.angle)
        return CGRect(
          x: center.x - halfWidth, y: center.y - halfHeight,
          width: 2 * halfWidth, height: 2 * halfHeight)
      }
      for (index, label) in labels.enumerated() {
        #expect(safeFrame.contains(label))
        if !stop {
          #expect(!labels[..<index].contains { $0.intersects(label) })
        }
      }
    }
  }

  @Test(arguments: [
    (40, 350, false), (335, 350, false), (185, 140, false), (185, 694, false),
    (40, 350, true), (335, 350, true), (185, 140, true), (185, 694, true),
  ])
  func bottleMiddleStaysInCenterOfFan(originX: Int, originY: Int, accessibility: Bool) throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: originX, y: originY),
        safeFrame: CGRect(x: 8, y: 100, width: 359, height: 610),
        count: 3, accessibility: accessibility, stop: false, centerMiddle: true))
    let ordered = layout.primary.map(\.angle).sorted()
    #expect(layout.primary[1].angle == ordered[1])
    let outer = layout.secondary[1][1].angle
    let primaryHit = hit(layout, radius: 66 * layout.scale, angle: layout.primary[1].angle)
    let timeHit = hit(layout, radius: 120 * layout.scale, angle: outer, previous: primaryHit)
    #expect(primaryHit.primary == 1)
    #expect(timeHit.primary == 1)
    #expect(timeHit.secondary == 1)
  }

  @Test func fullRingFitsOnlyWithSpaceOnEverySide() throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: 201, y: 446), safeFrame: safeFrame, count: 4, accessibility: false,
        stop: false))
    #expect(layout.primary.map(\.width) == [90, 90, 90, 90])
    expectBand(layout.primary, in: layout, radius: 98)
    #expect(layout.secondary.count == 4)
    for fan in layout.secondary {
      #expect(fan.map(\.width) == [120, 120, 120])
      expectBand(fan, in: layout, radius: 152)
    }
    let selected = hit(layout, radius: 66, angle: layout.primary[0].angle)
    for angle in stride(from: -180.0, through: 180, by: 15) {
      #expect(hit(layout, radius: 60, angle: angle).primary != nil)
      let outer = hit(layout, radius: 120, angle: angle, previous: selected)
      #expect(outer.primary == 0)
      #expect(outer.secondary != nil)
    }
  }

  @Test func stopUsesFanWhenOnlyInnerBandFitsAsFullRing() throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: 201, y: 680), safeFrame: safeFrame, count: 3, accessibility: false,
        stop: true))
    #expect(layout.primary.map(\.width) == [46, 46, 46])
    #expect(hit(layout, radius: 66, angle: -90).primary == nil)
  }

  @Test func disabledTimeRingKeepsPrimarySelectionAtNow() throws {
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: 201, y: 765), safeFrame: safeFrame, count: 3,
        accessibility: false, stop: false, timeRingEnabled: false))
    #expect(layout.secondary.isEmpty)
    let primary = hit(layout, radius: 66, angle: 90)
    let distant = hit(layout, radius: 140, angle: 90, previous: primary)
    #expect(primary.primary == 1)
    #expect(distant.primary == primary.primary)
    #expect(!distant.outer)
    #expect(distant.secondary == nil)
  }

  @Test func stopFanShrinksToFitWithoutAnOuterZone() throws {
    let frame = CGRect(x: 0, y: 0, width: 154, height: 200)
    let layout = try #require(
      RadialLayout(
        origin: CGPoint(x: 77, y: 190), safeFrame: frame, count: 3, accessibility: false,
        stop: true))
    #expect(layout.primary.map(\.width) == [34, 34, 34])
    #expect(layout.secondary.isEmpty)
    expectBand(layout.primary, in: layout, radius: 98, frame: frame)
    let distant = hit(layout, radius: 160, angle: 90)
    #expect(distant.primary == 1)
    #expect(!distant.outer)
    #expect(distant.secondary == nil)
    #expect(
      RadialLayout(
        origin: CGPoint(x: 70, y: 190), safeFrame: CGRect(x: 0, y: 0, width: 140, height: 200),
        count: 3, accessibility: false, stop: true) == nil)
  }

  @Test func hubAndOuterHysteresisLockAndReleasePrimary() throws {
    let layout = try dockedLayout()
    let inner = hit(layout, radius: 113.9, angle: 90)
    #expect(inner.primary == 1)
    #expect(!inner.outer)
    #expect(hit(layout, radius: 33.9, angle: 90, previous: inner).hub)
    #expect(hit(layout, radius: 34, angle: 90).primary == 1)

    let angle = layout.secondary[1][2].angle
    let outer = hit(layout, radius: 114, angle: angle, previous: inner)
    #expect(outer.primary == 1)
    #expect(outer.secondary == 2)
    #expect(outer.outer)
    #expect(hit(layout, radius: 106, angle: angle, previous: outer) == outer)
    let unlocked = hit(layout, radius: 105.9, angle: 44, previous: outer)
    #expect(unlocked.primary == 2)
    #expect(unlocked.secondary == nil)
    #expect(!unlocked.outer)
    let missedTime = hit(layout, radius: 500, angle: -90, previous: outer)
    #expect(missedTime.primary == 1)
    #expect(missedTime.secondary == nil)
    let direct = hit(layout, radius: 500, angle: 90)
    #expect(direct.primary == 1)
    #expect(direct.secondary == 1)
  }

  @Test func angularHysteresisAndEndSlopApplyToBothFans() throws {
    let layout = try dockedLayout()
    let left = hit(layout, radius: 66, angle: 136)
    #expect(left.primary == 0)
    #expect(hit(layout, radius: 66, angle: 109, previous: left).primary == 0)
    #expect(hit(layout, radius: 66, angle: 108, previous: left).primary == 1)
    #expect(hit(layout, radius: 66, angle: 169).primary == 0)
    #expect(hit(layout, radius: 66, angle: 169.1, previous: left).primary == nil)

    let time = hit(layout, radius: 120, angle: 90)
    #expect(time.secondary == 1)
    #expect(hit(layout, radius: 120, angle: 110, previous: time).secondary == 1)
    #expect(hit(layout, radius: 120, angle: 111, previous: time).secondary == 0)
    #expect(hit(layout, radius: 120, angle: 148, previous: time).secondary == 0)
    #expect(hit(layout, radius: 120, angle: 148.1, previous: time).secondary == nil)
  }

  private func dockedLayout() throws -> RadialLayout {
    try #require(
      RadialLayout(
        origin: CGPoint(x: 201, y: 765), safeFrame: safeFrame, count: 3, accessibility: false,
        stop: false))
  }

  private func hit(
    _ layout: RadialLayout, radius: CGFloat, angle: Double, previous: RadialLayout.Hit = .init()
  ) -> RadialLayout.Hit {
    layout.hit(RadialLayout.point(layout.origin, radius, angle), previous: previous)
  }

  private func expectBand(
    _ segments: [RadialLayout.Segment], in layout: RadialLayout, radius: CGFloat,
    frame: CGRect? = nil
  ) {
    let frame = (frame ?? safeFrame).insetBy(dx: -0.000_001, dy: -0.000_001)
    let positions = segments.map {
      RadialLayout.point(layout.origin, radius * layout.scale, $0.angle).x
    }
    #expect(zip(positions, positions.dropFirst()).allSatisfy { $0 <= $1 + 0.000_001 })
    for segment in segments {
      for fraction in 0...20 {
        let angle = segment.angle + segment.width * (Double(fraction) / 20 - 0.5)
        #expect(frame.contains(RadialLayout.point(layout.origin, radius * layout.scale, angle)))
      }
    }
  }
}
