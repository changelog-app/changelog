import Foundation

enum MinuteText {
  static func ago(_ date: Date, now: Date) -> String {
    let interval = now.timeIntervalSince(date)
    let minutes = Int(abs(interval) / 60)
    guard minutes > 0 else { return "just now" }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [hours > 0 ? "\(hours) h" : nil, remainder > 0 ? "\(remainder) min" : nil]
    let value = parts.compactMap { $0 }.joined(separator: " ")
    return interval >= 0 ? "\(value) ago" : "in \(value)"
  }

  static func elapsed(_ start: Date, now: Date) -> String {
    "\(Int(max(0, now.timeIntervalSince(start)) / 60)) min"
  }

  static func spokenAge(_ date: Date, now: Date) -> String {
    let interval = now.timeIntervalSince(date)
    guard abs(interval) >= 60 else { return "just now" }
    let age = spokenDuration(Int(abs(interval) / 60))
    return interval >= 0 ? "\(age) ago" : "in \(age)"
  }

  static func spokenElapsed(_ start: Date, now: Date) -> String {
    spokenDuration(Int(max(0, now.timeIntervalSince(start)) / 60))
  }

  private static func spokenDuration(_ minutes: Int) -> String {
    let hours = minutes / 60
    let remainder = minutes % 60
    let hourText = Duration.seconds(hours * 3600).formatted(.units(allowed: [.hours], width: .wide))
    let minuteText = Duration.seconds(remainder * 60)
      .formatted(.units(allowed: [.minutes], width: .wide))
    if hours == 0 { return minuteText }
    return remainder == 0 ? hourText : "\(hourText) \(minuteText)"
  }
}
