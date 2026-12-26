import Foundation

#if canImport(CoreGraphics)
  import CoreGraphics
#endif

public struct RadialLayout: Sendable {
  public struct Segment: Sendable {
    public let angle: Double
    public let width: Double
  }

  public struct Hit: Equatable, Sendable {
    public var primary: Int?
    public var secondary: Int?
    public var outer: Bool = false
    public var hub: Bool = false

    public init() {}
  }

  public let origin: CGPoint
  public let scale: CGFloat
  public let primary: [Segment]
  public let secondary: [[Segment]]
  public let opensDown: Bool
  public var hubRadius: CGFloat { Self.cancelRadius * scale }

  private static let cancelRadius: CGFloat = 34

  public init?(
    origin: CGPoint, safeFrame: CGRect, count: Int, accessibility: Bool, stop: Bool,
    timeRingEnabled: Bool = true, centerMiddle: Bool = false
  ) {
    guard (2...4).contains(count), !safeFrame.isEmpty, !safeFrame.isInfinite,
      origin.x.isFinite, origin.y.isFinite
    else { return nil }

    let scale: CGFloat = accessibility ? 1.42 : 1
    let placement = Placement(origin: origin, frame: safeFrame, scale: scale)
    let preferred: Double = origin.y >= safeFrame.midY ? 90 : -90
    let reach = Band.secondary.outer * scale
    let full = Self.cardinalAngles.allSatisfy {
      placement.contains(Self.point(origin, reach, $0), padding: .zero)
    }

    let initialWidth: Double = count == 4 ? 38 : 46
    var inner: [Segment]
    let center: Double
    if full {
      center = preferred
      inner = placement.segments(count: count, width: 360 / Double(count), center: center)
    } else {
      let band: Band = stop ? .stop : .primary
      guard
        let fit = stride(from: initialWidth, through: 34, by: -2).lazy.compactMap({ width in
          placement.fit(count: count, width: width, preferred: preferred, band: band)
        }).first
      else { return nil }
      (center, inner) = fit
    }

    if centerMiddle, count == 3, let middle = Self.nearest(to: center, in: inner), middle != 1 {
      let segment = inner.remove(at: middle)
      inner.insert(segment, at: 1)
    }

    let hasSecondary = !stop && timeRingEnabled
    let outer: [[Segment]] =
      hasSecondary
      ? inner.compactMap {
        if full {
          return placement.segments(count: 3, width: 360 / 3, center: $0.angle)
        }
        return placement.fit(count: 3, width: 32, preferred: $0.angle, band: .secondary)?.segments
      }
      : []
    guard !hasSecondary || outer.count == inner.count else { return nil }

    self.origin = origin
    self.scale = scale
    self.primary = inner
    self.secondary = outer
    self.opensDown = sin(center * .pi / 180) < 0
  }

  public static func point(_ origin: CGPoint, _ radius: CGFloat, _ angle: Double) -> CGPoint {
    let radians = angle * .pi / 180
    return CGPoint(x: origin.x + radius * cos(radians), y: origin.y - radius * sin(radians))
  }

  public static func heldLabelLane(
    faceWidth: CGFloat, hubX: CGFloat, hubRadius: CGFloat, inset: CGFloat,
    minimumWidth: CGFloat = 32
  ) -> ClosedRange<CGFloat>? {
    let left = hubX >= faceWidth / 2
    let start = left ? inset : max(inset, hubX + hubRadius + inset)
    let end = left ? min(faceWidth - inset, hubX - hubRadius - inset) : faceWidth - inset
    guard end > start, end - start >= minimumWidth else { return nil }
    return start...end
  }

  public func hit(_ location: CGPoint, previous: Hit) -> Hit {
    let horizontal = location.x - origin.x
    let vertical = origin.y - location.y
    let distance = hypot(horizontal, vertical) / scale
    var hit = Hit()
    guard distance.isFinite else { return hit }
    if distance < Self.cancelRadius - Self.tolerance {
      hit.hub = true
      return hit
    }

    let angle = atan2(vertical, horizontal) * 180 / .pi
    let onPrimary = Self.segment(at: angle, in: primary, previous: previous.primary)
    guard !secondary.isEmpty, distance >= (previous.outer ? 106 : 114) - Self.tolerance else {
      hit.primary = onPrimary
      return hit
    }

    hit.outer = true
    if let locked = previous.primary, primary.indices.contains(locked) {
      hit.primary = locked
    } else if let nearest = Self.nearest(to: angle, in: primary) {
      let time = Self.segment(at: angle, in: secondary[nearest], previous: nil)
      if onPrimary != nil || time != nil {
        hit.primary = nearest
      }
    }
    if let locked = hit.primary {
      let prior = previous.outer && previous.primary == locked ? previous.secondary : nil
      hit.secondary = Self.segment(at: angle, in: secondary[locked], previous: prior)
    }
    return hit
  }

  private static let tolerance = 1e-9
  private static let cardinalAngles = [0.0, 90, 180, 270]

  private static func delta(_ angle: Double, _ center: Double) -> Double {
    let difference = (angle - center).truncatingRemainder(dividingBy: 360)
    if difference > 180 { return difference - 360 }
    if difference < -180 { return difference + 360 }
    return difference
  }

  private static func nearest(to angle: Double, in segments: [Segment]) -> Int? {
    segments.indices.min {
      abs(delta(angle, segments[$0].angle)) < abs(delta(angle, segments[$1].angle))
    }
  }

  private static func segment(at angle: Double, in segments: [Segment], previous: Int?) -> Int? {
    guard let nearest = nearest(to: angle, in: segments) else { return nil }
    let halfWidth = segments[nearest].width / 2
    guard abs(delta(angle, segments[nearest].angle)) <= halfWidth + 10 + tolerance
    else { return nil }
    guard let previous, segments.indices.contains(previous) else { return nearest }
    return abs(delta(angle, segments[previous].angle)) <= halfWidth + 4 + tolerance
      ? previous : nearest
  }

  private struct Band: Equatable {
    let inner: CGFloat
    let outer: CGFloat
    let label: CGFloat
    let labelPadding: CGSize

    static let primary = Band(
      inner: 88, outer: 98, label: 66, labelPadding: CGSize(width: 24, height: 10))
    static let stop = Band(
      inner: 88, outer: 98, label: 66, labelPadding: CGSize(width: 29, height: 23))
    static let secondary = Band(
      inner: 142, outer: 152, label: 120, labelPadding: CGSize(width: 27, height: 22))
  }

  private typealias Fit = (center: Double, segments: [Segment])

  private struct Placement {
    let origin: CGPoint
    let frame: CGRect
    let scale: CGFloat

    func contains(_ point: CGPoint, padding: CGSize) -> Bool {
      point.x - padding.width >= frame.minX - tolerance
        && point.x + padding.width <= frame.maxX + tolerance
        && point.y - padding.height >= frame.minY - tolerance
        && point.y + padding.height <= frame.maxY + tolerance
    }

    func segments(count: Int, width: Double, center: Double) -> [Segment] {
      (0..<count).map {
        Segment(angle: center + (Double($0) - Double(count - 1) / 2) * width, width: width)
      }.sorted {
        let lhs = point(.zero, 1, $0.angle)
        let rhs = point(.zero, 1, $1.angle)
        return abs(lhs.x - rhs.x) > tolerance ? lhs.x < rhs.x : lhs.y < rhs.y
      }
    }

    func fit(count: Int, width: Double, preferred: Double, band: Band) -> Fit? {
      for step in 0..<720 {
        let offset = Double((step + 1) / 2) / 2 * (step.isMultiple(of: 2) ? -1 : 1)
        let center = preferred + offset
        let angleExtent = Double(count) * width / 2
        let angles =
          [center - angleExtent, center + angleExtent]
          + cardinalAngles.filter { abs(delta($0, center)) <= angleExtent }
        guard
          angles.allSatisfy({ angle in
            contains(point(origin, band.inner * scale, angle), padding: .zero)
              && contains(point(origin, band.outer * scale, angle), padding: .zero)
          })
        else { continue }

        let segments = segments(count: count, width: width, center: center)
        let padding = band.labelPadding
        let labelPadding = CGSize(width: padding.width * scale, height: padding.height * scale)
        let labels = segments.map { point(origin, band.label * scale, $0.angle) }
        guard labels.allSatisfy({ contains($0, padding: labelPadding) }) else { continue }
        if band == .secondary {
          let overlaps = labels.enumerated().contains { index, label in
            labels[..<index].contains {
              abs($0.x - label.x) < 2 * labelPadding.width
                && abs($0.y - label.y) < 2 * labelPadding.height
            }
          }
          if overlaps { continue }
        }
        return (center, segments)
      }
      return nil
    }
  }
}
