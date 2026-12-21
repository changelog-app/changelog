import Core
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

  static func pastDuration(seconds: TimeInterval, spoken: Bool = false) -> String {
    if seconds < 60 {
      let minimum = spoken ? DurationText.spoken(minutes: 1) : DurationText.compact(minutes: 1)
      return "under \(minimum)"
    }
    return spoken ? DurationText.spoken(seconds: seconds) : DurationText.compact(seconds: seconds)
  }

  static func ago(_ date: Date, now: Date, spoken: Bool = false) -> String {
    let interval = now.timeIntervalSince(date)
    if (-60...0).contains(interval) { return "just now" }
    return spoken ? DurationText.spokenAgo(date, now: now) : DurationText.ago(date, now: now)
  }

  static func lastFeedLines(
    start: Date, end: Date, now: Date, side: String?, spoken: Bool = false
  ) -> LastFeedLines {
    let nursing = side.map { "nursing, \($0) \($0 == "both" ? "sides" : "side")" } ?? "nursing"
    return LastFeedLines(
      ended: "Ended \(ago(end, now: now, spoken: spoken))",
      duration: pastDuration(seconds: end.timeIntervalSince(start), spoken: spoken), side: nursing)
  }
}
