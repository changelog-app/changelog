import Core
import SwiftUI

typealias JournalRead = (events: [CareEvent], newerEntries: NewerEntries)

/// The log as the screens read it. Built on the journal actor: it takes long for a long log.
struct RestoredSnapshot: Sendable {
  var history: JournalRead
  let timeline: Timeline
  let summary: Summary
  let observedIDs: [UUID: [UUID]]

  init(reading journal: isolated Journal) throws {
    self.init(try journal.loadWithNewerEntries(), journal: journal)
  }

  init(_ history: JournalRead, journal: isolated Journal) {
    self.init(history, timeline: journal.timeline(of: history.events))
  }

  init(_ history: JournalRead, timeline: Timeline? = nil) {
    self.history = history
    let timeline = timeline ?? Timeline(events: history.events)
    self.timeline = timeline
    summary = Summary(timeline: timeline)
    observedIDs = Timeline.observedIDs(in: history.events)
  }
}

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
