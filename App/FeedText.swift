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
    if abs(interval) >= 24 * 60 * 60 {
      return Date.AnchoredRelativeFormatStyle(anchor: date).format(now)
    }
    return MinuteText.ago(date, now: now)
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
