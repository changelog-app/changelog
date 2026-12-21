import Foundation

public struct LogTimeOffset: Equatable, Sendable {
  public static let stepMinutes = 5
  public static let maximumMinutes = 24 * 60

  public let minutes: Int

  public init(minutes: Int = 0) {
    self.minutes = min(Self.maximumMinutes, max(0, minutes))
  }

  public var steppedEarlier: Self { Self(minutes: minutes + Self.stepMinutes) }
  public var steppedLater: Self { Self(minutes: minutes - Self.stepMinutes) }

  public func date(at base: Date) -> Date {
    base.addingTimeInterval(-TimeInterval(minutes) * 60)
  }

  public var label: String {
    minutes == 0 ? "Now" : "\(DurationText.compact(minutes: minutes)) ago"
  }

  public var spokenLabel: String {
    minutes == 0 ? "Now" : "\(DurationText.spoken(minutes: minutes)) ago"
  }
}
