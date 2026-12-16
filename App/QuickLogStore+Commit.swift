import Core
import Foundation

extension QuickLogStore {
  convenience init(journal: Journal, publisher: SnapshotPublisher = .live) {
    self.init(source: .local(journal), widgetPublisher: publisher)
  }

  convenience init(session: SyncSession) {
    self.init(source: .practice(session), widgetPublisher: .live)
  }

  var syncEnabled: Bool { session != nil }

  func attribution(for entryID: UUID) -> String? {
    session?.attribution(for: events.first { $0.id == entryID }?.by)
  }

  func endedAttribution(for entryID: UUID) -> String? {
    session?.attribution(for: timeline.session(entryID)?.endedBy)
  }

  func closedSessionBanner(_ result: CommitResult) -> Banner? {
    guard case .alreadyStopped(let author, let end) = result else { return nil }
    return session?.attribution(for: author).map { .alreadyStopped(by: $0, at: end) }
  }

  func syncStatus(for entryID: UUID) -> SyncStatus? {
    guard syncEnabled else { return nil }
    let related = Timeline.observedIDs(for: entryID, in: events)
    return outboundStatus(for: related.isEmpty ? [entryID] : related)
  }

  private var pendingForDisplay: Set<UUID> {
    let known = verifiedForSync.filter { syncState?.status(for: $0) != .synced }
    return known.union(syncState?.pendingIDs ?? [])
  }

  var pendingSyncCount: Int { pendingForDisplay.count }

  var aggregateSyncStatus: SyncStatus? {
    guard syncEnabled, syncState != nil || catchUpFailed else { return nil }
    return outboundStatus(for: pendingForDisplay)
  }

  private func outboundStatus(for ids: some Sequence<UUID>) -> SyncStatus {
    var status = SyncStatus.synced
    for id in ids {
      switch syncState?.status(for: id) ?? .waiting {
      case .failed: return .failed
      case .waiting: status = .waiting
      case .synced: break
      }
    }
    return status
  }

  func retrySync() async {
    queueSync()
    await syncTask?.value
  }

  func queueSync() {
    guard let session else { return }
    // Freeze eligibility before yielding. A later append may land but fail its read-back.
    let eligible = verifiedForSync
    let previous = syncTask
    syncTask = Task {
      await previous?.value
      do {
        let state = try await session.synchronize(only: eligible)
        syncState = state
        verifiedForSync = verifiedForSync.filter { state.status(for: $0) != .synced }
        catchUpFailed = state.catchUpFailed
        project(try await session.journal.load())
      } catch {
        catchUpFailed = true
      }
    }
  }

  func commit(
    _ event: CareEvent, expecting entry: Entry?, journal: Journal, publisher: SnapshotPublisher
  ) async -> CommitResult {
    #if DEBUG && targetEnvironment(simulator)
      if let qaBeforeNursingStop, case .nursingStop(let startID) = event.kind {
        self.qaBeforeNursingStop = nil
        do {
          try await qaBeforeNursingStop(startID)
        } catch {
          return .notConfirmed
        }
      }
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return .notConfirmed
      }
    #endif
    return await CareLog.commit(event, expecting: entry, journal: journal, publisher: publisher)
  }

  static func recover(
    _ event: CareEvent, after anchor: UUID?, expecting value: Entry?, journal: isolated Journal,
    publisher: SnapshotPublisher
  ) async throws -> ([CareEvent], CommitResult?) {
    let events = try CareLog.load(journal: journal, recovering: event, publisher: publisher)
    if events.contains(event) { return (events, nil) }
    let next = anchor.flatMap { id in events.lastIndex { $0.id == id } }.map { $0 + 1 } ?? 0
    let amountOwner: UUID?
    if case .pumpAmount(let target, _) = event.kind {
      if case .pumpStop(let startID) = events.first(where: { $0.id == target })?.kind {
        amountOwner = startID
      } else {
        amountOwner = target
      }
    } else {
      amountOwner = nil
    }
    if events[next...].contains(where: {
      overtakes($0.kind, pending: event.kind, amountOwner: amountOwner)
    }) {
      if case .correction = event.kind { return (events, .invalidEntry(.entryChanged)) }
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id):
        if let session = Timeline(events: events).session(id), let end = session.end {
          return (events, .alreadyStopped(by: session.endedBy, at: end))
        }
      default: break
      }
      return (events, .feedChanged)
    }
    let start: Entry? =
      switch event.kind {
      case .nursingStart(let side): .nursing(start: event.date, end: nil, side: side)
      case .pumpStart: .pumping(start: event.date)
      default: nil
      }
    if let start {
      let error = CorrectionValidator.validateTimes(
        start, excluding: event.id, timeline: Timeline(events: events), now: .now)
      if let error { return (events, .invalidEntry(error)) }
    }
    // Keep stale checks and append on the journal actor, including Shortcut writes.
    return (
      events, await CareLog.commit(event, expecting: value, journal: journal, publisher: publisher)
    )
  }

  private nonisolated static func overtakes(
    _ newer: CareEvent.Kind, pending: CareEvent.Kind, amountOwner: UUID?
  ) -> Bool {
    switch (pending, newer) {
    case (.pumpAmount, .correction(let id, _, _)): id == amountOwner
    case (.nursingStart, .nursingStart), (.pumpStart, .pumpStart): true
    case (.nursingSwitch(let id, _), .nursingSwitch(let other, _)),
      (.nursingSwitch(let id, _), .nursingStop(let other)),
      (.nursingStop(let id), .nursingSwitch(let other, _)),
      (.nursingStop(let id), .nursingStop(let other)),
      (.pumpStop(let id), .pumpStop(let other)),
      (.pumpAmount(let id, _), .pumpAmount(let other, _)),
      (.correction(let id, _, _), .correction(let other, _, _)),
      (.nursingSwitch(let id, _), .correction(let other, _, _)),
      (.nursingStop(let id), .correction(let other, _, _)),
      (.pumpStop(let id), .correction(let other, _, _)):
      id == other
    default: false
    }
  }
}
