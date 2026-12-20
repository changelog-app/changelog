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

  public var label: String { label(spoken: false) }
  public var spokenLabel: String { label(spoken: true) }

  private func label(spoken: Bool) -> String {
    guard minutes > 0 else { return "Now" }
    let (hours, remaining) = minutes.quotientAndRemainder(dividingBy: 60)
    var parts: [String] = []
    if hours > 0 {
      let unit = spoken ? (hours == 1 ? "hour" : "hours") : "h"
      parts.append("\(hours) \(unit)")
    }
    if remaining > 0 {
      let unit = spoken ? (remaining == 1 ? "minute" : "minutes") : "min"
      parts.append("\(remaining) \(unit)")
    }
    return parts.joined(separator: " ") + " ago"
  }
}
