import Core
import Foundation

extension ShortcutEnvironment {
  func enrolledStore() async -> QuickLogStore? {
    guard SyncPolicy.realDataEnabled, let store = await sharing(),
      store.journal === journal, store.session == nil, store.localAuthor != nil
    else { return nil }
    return store
  }

  func commitVerified(_ kind: CareEvent.Kind, at date: Date = .now) async -> CommitResult {
    let store = await enrolledStore()
    let result: CommitResult
    if case .bottle(let amount, let milk) = kind {
      result = await CareLog.saveBottle(
        amount: amount, milk: milk, at: date, journal: journal, publisher: publisher,
        author: store?.localAuthor, protectedDataAvailable: protectedDataAvailable)
    } else {
      result = await CareLog.commit(
        CareEvent(date: date, kind: kind, by: store?.localAuthor), journal: journal,
        publisher: publisher, protectedDataAvailable: protectedDataAvailable)
    }
    if case .saved = result { await finishSave(store) }
    return result
  }

  func finishSave(_ store: QuickLogStore?) async {
    await publisher.finishPublication()
    guard let store, let flow = store.sharing, let live = store.live,
      let member = flow.liveMembership, !member.practice
    else { return }
    if let events = try? await journal.load(), flow.liveMembership == member {
      store.project(events)
    }
    Task {
      guard flow.liveMembership == member else { return }
      _ = await live.fetch(flow: flow, upload: true)
    }
  }
}

extension QuickLogStore {
  func resetLiveState() {
    live = nil
    syncState = nil
    verifiedForSync.removeAll()
    catchUpFailed = false
  }

  var verifiedLiveIDs: Set<UUID> {
    var ids = Set(events.map(\.id))
    for failure in failures {
      ids.remove(failure.id)
      if let stop = pastFeedStops[failure.id] { ids.remove(stop.id) }
    }
    return ids
  }

  func restoreRealTimers(author: UUID) async {
    guard session == nil, localAuthor == author, journal === CareJournal.shared else { return }
    await Self.restoreRealTimers(journal: journal, publisher: publisher, author: author)
  }

  private static func restoreRealTimers(
    journal: isolated Journal, publisher: SnapshotPublisher, author: UUID
  ) {
    guard !Task.isCancelled, let events = try? journal.load() else { return }
    publisher.publishTimers(events, realAuthor: author)
  }

  func applyLive(_ merged: [CareEvent], state: SyncStateSnapshot) async {
    syncState = state
    catchUpFailed = state.catchUpFailed
    verifiedForSync.subtract(merged.map(\.id))
    let previous = events
    guard previous != merged,
      await Self.publishMerge(merged, journal: journal, publisher: publisher),
      events == previous
    else { return }
    project(merged)
  }

  private static func publishMerge(
    _ merged: [CareEvent], journal: isolated Journal, publisher: SnapshotPublisher
  ) -> Bool {
    // An intervening shortcut already published a newer snapshot on this actor.
    guard (try? journal.load()) == merged else { return false }
    publisher.publish(merged)
    if journal === CareJournal.shared { publisher.publishTimers(merged, merged: true) }
    return true
  }

  func correct(
    _ id: UUID, replacement: Entry?, expecting value: Entry? = nil, eventID: UUID = UUID()
  ) async -> Bool {
    guard phase == .ready, !failures.contains(where: { $0.id == eventID }),
      value != nil || validation(for: id, replacement: replacement) == nil
    else {
      return false
    }
    if replacement == nil {
      guard let original = value ?? entries.first(where: { $0.id == id })?.value else {
        return false
      }
      pendingRemovals[eventID] = TimelineEntry(id: id, value: original)
    }
    expectedEntries[eventID] = value
    let observed = Timeline.observedIDs(for: id, in: events)
    return await save(
      CareEvent(
        id: eventID, kind: .correction(entryID: id, replacement: replacement, observed: observed)))
  }

}

extension QuickLogStore {
  var localAuthor: UUID? {
    if let session { return session.caregiverID }
    guard SyncPolicy.realDataEnabled, let member = sharing?.liveMembership, !member.practice else {
      return nil
    }
    return member.join
  }

  var syncEnabled: Bool { localAuthor != nil }

  private func name(for author: UUID?) -> String? {
    if let session { return session.attribution(for: author) }
    guard let localAuthor, let author else { return nil }
    let display = sharing?.roster?.first { $0.joinID == author }?.displayName
    return Attribution.name(
      for: author, caregiverID: localAuthor, names: display.map { [author: $0] } ?? [:])
  }

  func attribution(for entryID: UUID) -> String? {
    name(for: events.first { $0.id == entryID }?.by)
  }

  func endedAttribution(for entryID: UUID) -> String? {
    name(for: timeline.session(entryID)?.endedBy)
  }

  func closedSessionBanner(_ result: CommitResult) -> Banner? {
    guard case .alreadyStopped(let author, let end) = result else { return nil }
    return name(for: author).map { .alreadyStopped(by: $0, at: end) }
  }

  func retrySync() async {
    if session == nil {
      if syncEnabled { await live?.retry() }
      return
    }
    queueSync()
    await syncTask?.value
  }

  func queueSync() {
    guard let session else {
      if syncEnabled { live?.localSave() }
      return
    }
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
}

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
