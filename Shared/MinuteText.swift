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
}
