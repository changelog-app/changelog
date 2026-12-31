import CoreGraphics
import SwiftUI

/// The size of the six-hour line on the first screen. The free space never swaps one for the other.
enum RecentLineForm: Equatable {
  case full, small

  /// At least this much between the line and what stands above and below it.
  static let air: CGFloat = 12
  /// The line needs this much more room to come back, so it doesn't flicker at the limit.
  static let spare: CGFloat = 8

  /// `height`: the list between the bars, without a message. Nursing is no input, so Start and Stop
  /// keep the size.
  init?(height: CGFloat, buttonRows: Int, typeSize: DynamicTypeSize) {
    guard height > 0, !typeSize.isAccessibilitySize else { return nil }
    self = buttonRows <= 2 && height >= Self.fullHeight(typeSize) ? .full : .small
  }

  /// Where the full line fits at rest under two rows of buttons. Measured at each text size.
  private static func fullHeight(_ typeSize: DynamicTypeSize) -> CGFloat {
    switch typeSize {
    case ...DynamicTypeSize.large: 670
    case .xLarge: 708
    case .xxLarge: 746
    default: 782
    }
  }

  var metrics: Pebble.RecentLineMetrics {
    self == .full ? Pebble.RecentLine.full : Pebble.RecentLine.small
  }

  func label(scale: CGFloat) -> CGFloat {
    min(metrics.label * scale, Pebble.DayLine.labelMax)
  }

  func height(scale: CGFloat) -> CGFloat {
    metrics.labelTop + Self.lineHeight(label(scale: scale))
  }

  func room(scale: CGFloat) -> CGFloat { height(scale: scale) + 2 * Self.air }

  static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.2).rounded(.up) }
}

/// Whether the first screen shows its line. The newest day has no line of its own meanwhile, so this
/// changes only at the top of the list: nothing moves while someone reads.
struct RecentLineSpace: Equatable {
  private(set) var isShown = false
  private(set) var atTop = true
  private(set) var free: CGFloat = 0
  private(set) var room: CGFloat?

  private var fits: Bool { room.map { free >= $0 } ?? false }

  /// Out of sight while the space is too small, also where `isShown` has to wait for the top.
  var isDrawn: Bool { isShown && fits }

  var canReturn: Bool {
    atTop && !isShown && (room.map { free >= $0 + RecentLineForm.spare } ?? false)
  }

  /// `room` is nil without a form, like at accessibility sizes: the day gets its line back at once.
  mutating func measure(free: CGFloat, room: CGFloat?) {
    self.free = free
    self.room = room
    follow()
  }

  mutating func scroll(atTop: Bool) {
    self.atTop = atTop
    follow()
  }

  /// The layout is still.
  mutating func settle() {
    if canReturn { isShown = true }
  }

  private mutating func follow() {
    if room == nil || (atTop && !fits) { isShown = false }
  }
}
