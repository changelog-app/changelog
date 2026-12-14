import Core
import SwiftUI

@MainActor
@Observable
final class QuickLogStore {
  enum Phase {
    case unloaded, working, ready, unavailable
  }

  private let journal: Journal
  private var events: [CareEvent] = []
  private var unconfirmedEvent: CareEvent?
  private(set) var phase: Phase = .unloaded
  private(set) var summary: Summary?
  private(set) var notice: String?

  init(journal: Journal) {
    self.journal = journal
  }

  func refresh() async {
    guard phase != .working else { return }
    phase = .working
    await reload()
  }

  func save(_ kind: CareEvent.Kind) async -> Bool {
    guard phase == .ready, let summary else { return false }
    switch kind {
    case .nursingStart where summary.openNursing != nil: return false
    case .nursingStop(let id) where summary.openNursing?.id != id: return false
    default: break
    }

    phase = .working
    notice = nil
    let event = CareEvent(kind: kind)
    do {
      try await journal.append(event)
    } catch {
      // The write may have reached disk even if verification failed.
      unconfirmedEvent = event
      return await reload()
    }
    events.append(event)
    self.summary = Summary(events: events)
    phase = .ready
    tell("Saved")
    return true
  }

  @discardableResult
  private func reload() async -> Bool {
    do {
      events = try await journal.load(recovering: unconfirmedEvent)
      summary = Summary(events: events)
      phase = .ready
      if let unconfirmedEvent {
        self.unconfirmedEvent = nil
        let found = events.contains(unconfirmedEvent)
        tell(
          found
            ? "The entry is in your journal. You don’t need to log it again."
            : "The entry wasn’t saved. You can log it again."
        )
        return found
      }
      notice = nil
      return true
    } catch {
      summary = nil
      phase = .unavailable
      tell(
        unconfirmedEvent == nil
          ? "Can’t read your journal. Reload it to keep logging."
          : "Can’t confirm your last entry. Reload your journal before logging it again."
      )
      return false
    }
  }

  private func tell(_ message: String) {
    notice = message
    AccessibilityNotification.Announcement(message).post()
  }
}
