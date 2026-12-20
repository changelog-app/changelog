import Core
import Foundation

extension QuickLogStore {
  func refresh() async {
    guard phase != .working else {
      if summary != nil { await retrySync() }
      return
    }
    let pending = failures
    phase = .working
    do {
      if let accountFiles, pending.isEmpty, try accountFiles.realJournalAbsent {
        // A foreground/relaunch after erase is not an edit. Leave the journal and widget absent.
        if journal === CareJournal.shared { await FeedTimers.clear(practice: false) }
        project([])
        show(nil)
        phase = .ready
        return
      }
      try await CareJournal.prepareForEdits(journal)
      try await session?.prepare()
    } catch {
      unavailable()
      return
    }
    guard await load(recovering: pending, publish: true) else {
      return
    }
    if let session {
      do {
        syncState = try await session.snapshot()
        verifiedForSync = syncState?.pendingIDs ?? []
      } catch {
        verifiedForSync = Set(events.map(\.id))
        catchUpFailed = true
      }
      verifiedForSync.subtract(pending.map(\.id))
      verifiedForSync.subtract(pending.compactMap { pastFeedStops[$0.id]?.id })
    }
    if banner == .unreadable { show(nil) }
    for event in pending where events.contains(event) {
      confirm(event)
    }
    phase = .ready
    await retrySync()
  }

  func load(recovering pending: [CareEvent] = [], publish: Bool = false) async -> Bool {
    do {
      project(
        try await Self.snapshot(
          journal: journal, pending: pending, publisher: publish ? publisher : nil,
          pairedStops: pastFeedStops))
      return true
    } catch {
      // Keep the last known summary (including the timer) behind disabled controls.
      unavailable()
      return false
    }
  }

  func unavailable() {
    phase = .unavailable
    show(.unreadable)
  }
}
