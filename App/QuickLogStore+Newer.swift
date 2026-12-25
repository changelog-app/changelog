import Core
import SwiftUI

typealias JournalRead = (events: [CareEvent], newerEntries: NewerEntries)

extension NewerEntries {
  var headline: String? {
    switch self {
    case .none: nil
    case .count(1): "1 entry needs a newer version of Changelog."
    case .count(let count): "\(count) entries need a newer version of Changelog."
    case .some: "Some entries need a newer version of Changelog."
    }
  }
}

struct NewerNoticeState {
  static let guidance = "Update the app to see everything."

  // nil until a successful read. A failed refresh preserves the last confirmed result.
  var entries: NewerEntries? {
    didSet {
      if entries?.headline == nil { announced = false }
    }
  }
  private var announced = false

  var message: String? {
    entries?.headline.map { "\($0) \(Self.guidance)" }
  }

  mutating func takeAnnouncement() -> String? {
    guard !announced, let message else { return nil }
    announced = true
    return message
  }
}

extension QuickLogStore {
  var newerEntries: NewerEntries? { newerNotice.entries }
  var newerEntriesMessage: String? { newerNotice.message }

  func refreshAfterJoin() async {
    newerNotice.entries = nil
    await refresh()
  }

  func announceNewerEntries() {
    if let message = newerNotice.takeAnnouncement() {
      AccessibilityNotification.Announcement(message).post()
    }
  }
}
