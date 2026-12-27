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

  struct NursingSplitLines {
    let duration: String
    let left: String
    let right: String
    let inline: String
    let spoken: String

    var title: String { String(localized: "Nursing, both sides, \(duration)") }
  }

  static func nursingSplitLines(_ split: NursingSplit) -> NursingSplitLines {
    let duration = pastDuration(seconds: split.totalSeconds)
    let left = pastDuration(seconds: split.leftSeconds)
    let right = pastDuration(seconds: split.rightSeconds)
    let spokenTotal = pastDuration(seconds: split.totalSeconds, spoken: true)
    let spokenLeft = pastDuration(seconds: split.leftSeconds, spoken: true)
    let spokenRight = pastDuration(seconds: split.rightSeconds, spoken: true)
    return NursingSplitLines(
      duration: duration,
      left: String(localized: "Left \(left)"),
      right: String(localized: "Right \(right)"),
      inline: String(localized: "Left \(left), right \(right)"),
      spoken: String(
        localized:
          "Nursing, both sides, \(spokenTotal) total. Left \(spokenLeft). Right \(spokenRight).")
    )
  }

  static func nursingTitle(_ side: Side?) -> String {
    switch side {
    case .left: String(localized: "Nursing, left side")
    case .right: String(localized: "Nursing, right side")
    case .both: String(localized: "Nursing, both sides")
    case nil: String(localized: "Nursing")
    }
  }

  static func sideAction(current: String?) -> SideAction {
    guard let current else { return .set }
    return current == "left" ? .switchRight : .switchLeft
  }

  static func pastDuration(
    seconds: TimeInterval, spoken: Bool = false, startsSentence: Bool = false
  ) -> String {
    if seconds < 60 {
      let under = startsSentence ? "Under" : "under"
      return "\(under) \(spoken ? "1 minute" : "1 min")"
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
