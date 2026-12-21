import Foundation

public enum DurationText {
  public static func compact(seconds: TimeInterval) -> String {
    compact(minutes: wholeMinutes(seconds))
  }

  public static func compact(minutes: Int) -> String {
    format(minutes, spoken: false)
  }

  public static func spoken(seconds: TimeInterval) -> String {
    spoken(minutes: wholeMinutes(seconds))
  }

  public static func spoken(minutes: Int) -> String {
    format(minutes, spoken: true)
  }

  public static func ago(_ date: Date, now: Date) -> String {
    relative(now.timeIntervalSince(date), spoken: false)
  }

  public static func spokenAgo(_ date: Date, now: Date) -> String {
    relative(now.timeIntervalSince(date), spoken: true)
  }

  private static func relative(_ seconds: TimeInterval, spoken: Bool) -> String {
    let minutes = wholeMinutes(abs(seconds))
    guard minutes > 0 else { return "just now" }
    let duration = format(minutes, spoken: spoken)
    return seconds >= 0 ? "\(duration) ago" : "in \(duration)"
  }

  private static func wholeMinutes(_ seconds: TimeInterval) -> Int {
    Int(exactly: (max(0, seconds) / 60).rounded(.down)) ?? 0
  }

  private static func format(_ minutes: Int, spoken: Bool) -> String {
    let (hours, remainder) = max(0, minutes).quotientAndRemainder(dividingBy: 60)
    let hourText = spoken ? "\(hours) \(hours == 1 ? "hour" : "hours")" : "\(hours)h"
    let minuteText =
      spoken ? "\(remainder) \(remainder == 1 ? "minute" : "minutes")" : "\(remainder)min"
    if hours == 0 { return minuteText }
    return remainder == 0 ? hourText : "\(hourText) \(minuteText)"
  }
}
