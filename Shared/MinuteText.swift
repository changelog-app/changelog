import Core
import Foundation

enum MinuteText {
  static func ago(_ date: Date, now: Date, spoken: Bool = false) -> String {
    let interval = now.timeIntervalSince(date)
    guard abs(interval) >= 60 else { return "just now" }
    let value =
      spoken ? DurationText.spoken(seconds: abs(interval))
      : DurationText.compact(seconds: abs(interval))
    return interval >= 0 ? "\(value) ago" : "in \(value)"
  }

  static func elapsed(_ start: Date, now: Date) -> String {
    DurationText.compact(seconds: now.timeIntervalSince(start))
  }

  static func spoken(_ date: Date, now: Date) -> String {
    ago(date, now: now, spoken: true)
  }

  static func spokenElapsed(_ start: Date, now: Date) -> String {
    DurationText.spoken(seconds: now.timeIntervalSince(start))
  }
}
