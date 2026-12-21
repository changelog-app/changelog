import Core
import Foundation

enum MinuteText {
  static func ago(_ date: Date, now: Date) -> String {
    DurationText.ago(date, now: now)
  }

  static func elapsed(_ start: Date, now: Date) -> String {
    DurationText.compact(seconds: now.timeIntervalSince(start))
  }

  static func spoken(_ date: Date, now: Date) -> String {
    DurationText.spokenAgo(date, now: now)
  }

  static func spokenElapsed(_ start: Date, now: Date) -> String {
    DurationText.spoken(seconds: now.timeIntervalSince(start))
  }
}
