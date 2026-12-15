import Core
import Foundation
import Observation

@MainActor
@Observable
final class QuickLogStore {
  enum Phase {
    case unloaded, working, ready, retryable, unavailable
  }

  enum Banner: Equatable {
    case saved(CareEvent)
    case failed(CareEvent)
    case unreadable
  }

  private let journal: Journal
  private var events: [CareEvent] = []
  private(set) var phase: Phase = .unloaded
  private(set) var summary: Summary?
  private(set) var banner: Banner?
  private(set) var savedCount = 0
  private(set) var failedCount = 0

  init(journal: Journal) {
    self.journal = journal
  }

  func refresh() async {
    guard phase != .working else { return }
    let pending: CareEvent?
    if case .failed(let event) = banner {
      pending = event
    } else {
      pending = nil
    }
    phase = .working
    guard await load(recovering: pending) else { return }
    if let pending {
      if events.contains(pending) {
        confirm(pending)
      } else {
        phase = .retryable
      }
    } else {
      if banner == .unreadable { banner = nil }
      phase = .ready
    }
  }

  func save(_ kind: CareEvent.Kind) async -> Bool {
    guard phase == .ready, let summary else { return false }
    switch kind {
    case .nursingStart where summary.openNursing != nil: return false
    case .nursingStop(let id) where summary.openNursing?.id != id: return false
    case .nursingSwitch(let id, _) where summary.openNursing?.id != id: return false
    default: break
    }

    phase = .working
    banner = nil
    return await append(CareEvent(kind: kind))
  }

  func retry() async -> Bool {
    guard phase == .retryable, case .failed(let event) = banner else { return false }
    phase = .working
    guard await load(recovering: event) else { return false }
    if events.contains(event) {
      confirm(event)
      return true
    }
    return await append(event)
  }

  func dismissSaved(_ eventID: UUID) {
    if case .saved(let event) = banner, event.id == eventID { banner = nil }
  }

  private func append(_ event: CareEvent) async -> Bool {
    switch await CareLog.commit(event, journal: journal) {
    case .saved:
      if await load(recovering: nil) {
        confirm(event)
      } else {
        savedCount += 1
      }
      return true
    case .alreadyRunning, .notRunning, .feedChanged:
      banner = nil
      if await load(recovering: nil) { phase = .ready }
      return false
    case .needsFirstUnlock, .notConfirmed:
      // Verification can fail after a write lands. Retry must check the same event.
      banner = .failed(event)
      phase = .retryable
      failedCount += 1
      return false
    }
  }

  private func load(recovering event: CareEvent?) async -> Bool {
    do {
      events = try await journal.load(recovering: event)
      summary = Summary(events: events)
      return true
    } catch {
      // Keep the last known summary (including the timer) behind disabled controls.
      phase = .unavailable
      if let event {
        banner = .failed(event)
        failedCount += 1
      } else {
        banner = .unreadable
      }
      return false
    }
  }

  private func confirm(_ event: CareEvent) {
    banner = .saved(event)
    phase = .ready
    savedCount += 1
  }
}
