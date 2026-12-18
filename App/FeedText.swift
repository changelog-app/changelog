import Foundation

enum FeedText {
  enum SideAction: Equatable {
    case set, switchLeft, switchRight
  }

  struct LastFeedLines {
    let ended: String
    let duration: String
    let side: String
  }

  static func sideAction(current: String?) -> SideAction {
    guard let current else { return .set }
    return current == "left" ? .switchRight : .switchLeft
  }

  static func pastDuration(seconds: TimeInterval) -> String {
    guard seconds >= 60 else { return "under 1 min" }
    let minutes = Int(seconds / 60)
    if minutes < 60 { return "\(minutes.formatted()) min" }
    return "\((minutes / 60).formatted()) h \((minutes % 60).formatted()) min"
  }

  static func ago(_ date: Date, now: Date) -> String {
    let interval = now.timeIntervalSince(date)
    if (-60...0).contains(interval) { return "just now" }
    let minutes = Int(abs(interval)) / 60
    guard minutes > 0 else { return "just now" }
    if minutes >= 24 * 60 {
      return Date.AnchoredRelativeFormatStyle(anchor: date).format(now)
    }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [hours > 0 ? "\(hours) h" : nil, remainder > 0 ? "\(remainder) min" : nil]
    let value = parts.compactMap { $0 }.joined(separator: " ")
    return interval >= 0 ? "\(value) ago" : "in \(value)"
  }

  static func lastFeedLines(
    start: Date, end: Date, now: Date, side: String?
  ) -> LastFeedLines {
    let nursing = side.map { "nursing, \($0) \($0 == "both" ? "sides" : "side")" } ?? "nursing"
    return LastFeedLines(
      ended: "Ended \(ago(end, now: now))",
      duration: pastDuration(seconds: end.timeIntervalSince(start)), side: nursing)
  }
}
