import Foundation

/// One verified sidecar per account/log. Never import confirmations from a different scope.
struct ScopedSyncState: Codable {
  var cursor: SyncCursor?
  var confirmed: Set<UUID> = []
  var conflicts: Set<UUID> = []
  // A concurrent merge can dirty a newer projection while the previous RPC is in flight.
  var summaryRevision: UUID?
  var summaryStamp: CareEvent.HLC?
  var lastSync: Date?
}

extension Journal {
  private func scopedURL(_ scope: SyncScope) -> URL {
    url.deletingLastPathComponent()
      .appendingPathComponent("live-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
  }

  /// Call after invalidating the session. Keep entries, archives and join receipts.
  public func clearSyncState(_ scope: SyncScope) throws {
    try requireSharing()
    guard try existingSharingDirectory() else { return }
    let file = scopedURL(scope)
    if try verifiedSidecar(file) != nil {
      try FileManager.default.removeItem(at: file)
      guard try verifiedSidecar(file) == nil else { throw JournalError.verificationFailed }
    }
  }

  func scopedState(_ scope: SyncScope) throws -> ScopedSyncState {
    try requireSharing()
    try prepareFile()
    guard let bytes = try verifiedSidecar(scopedURL(scope)) else { return ScopedSyncState() }
    return try JSONDecoder().decode(ScopedSyncState.self, from: bytes)
  }

  private func saveScoped(_ state: ScopedSyncState, scope: SyncScope) throws {
    try staged.replace(scopedURL(scope), with: JSONEncoder().encode(state))
  }

  func appendPractice(_ event: CareEvent, scope: SyncScope) throws -> AppendOutcome {
    let outcome = try append(event)
    if outcome == .saved, var state = try? scopedState(scope) {
      state.summaryRevision = UUID()
      // The local save already succeeded. Pending discovery repairs a missing checkpoint.
      try? saveScoped(state, scope: scope)
    }
    return outcome
  }

  func scopedPending(_ scope: SyncScope, author: UUID, only: Set<UUID>?) throws -> [PendingLine] {
    var state = try scopedState(scope)
    let pending = try Self.pendingLines(
      in: Self.replay(verifiedJournalBytes()), excluding: state.confirmed.union(state.conflicts),
      only: only, author: author)
    if !pending.isEmpty && state.summaryRevision == nil {
      state.summaryRevision = UUID()
      try saveScoped(state, scope: scope)
    }
    return pending
  }

  func mergeScoped(_ lines: [String], scope: SyncScope, cursor: SyncCursor? = nil) throws {
    var state = try scopedState(scope)
    let merged = try mergeRecords(lines, scoped: true)
    guard merged.result.rejected == 0 else { throw SyncFailure.invalidResponse }
    let matches = Set(merged.matching)
    // Includes first-time echoes: a crash can leave verified journal bytes without a checkpoint.
    let changed =
      !matches.isSubset(of: state.confirmed) || !merged.conflicts.isSubset(of: state.conflicts)
    state.conflicts.formUnion(merged.conflicts)
    state.confirmed.formUnion(matches)
    state.confirmed.subtract(state.conflicts)
    if changed {
      state.summaryRevision = UUID()
      // The RPC only accepts newer stamps. A previously pending ID can confirm without a new append.
      var clock = HybridClock(last: max(merged.stamp, state.summaryStamp ?? merged.stamp))
      state.summaryStamp = clock.tick(nowMs: CareEvent.milliseconds(now()) ?? 0)
    }
    if let cursor, state.cursor.map({ $0 < cursor }) != false {
      state.cursor = cursor
      try saveScoped(state, scope: scope)
    } else if changed {
      try saveScoped(state, scope: scope)
    }
  }

  func scopedSummary(_ scope: SyncScope) throws -> (SyncSummary, UUID)? {
    let state = try scopedState(scope)
    guard let revision = state.summaryRevision, let stamp = state.summaryStamp
    else { return nil }
    let history = try Self.replay(verifiedJournalBytes())
    // Unrelated pending uploads do not block retries of the last verified projection.
    let timeline = Timeline(
      events: history.events.filter { state.confirmed.contains($0.id) }, now: now())
    let summary = Summary(timeline: timeline)
    let nursing = summary.openNursing
    let fields = SyncSummary(
      lastFeedAtMs: summary.lastFeedStart.flatMap(CareEvent.milliseconds),
      lastDiaperAtMs: summary.lastDiaper.flatMap { CareEvent.milliseconds($0.date) },
      nursingSinceMs: nursing.flatMap { CareEvent.milliseconds($0.date) },
      nursingBy: nursing.flatMap { timeline.session($0.id)?.by },
      stamp: stamp)
    return (fields, revision)
  }

  func finishSummary(_ scope: SyncScope, revision: UUID) throws {
    var state = try scopedState(scope)
    guard state.summaryRevision == revision else { return }
    state.summaryRevision = nil
    try saveScoped(state, scope: scope)
  }

  func scopedWidgetState(_ scope: SyncScope, author: UUID) throws -> (
    events: [CareEvent], hasPendingUploads: Bool
  ) {
    let state = try scopedState(scope)
    let history = try Self.replay(verifiedJournalBytes())
    let pending = try Self.pendingLines(
      in: history, excluding: state.confirmed.union(state.conflicts),
      only: nil, author: author)
    let visible = state.confirmed.union(pending.map(\.id))
    return (
      history.events.filter { visible.contains($0.id) },
      !pending.isEmpty || state.summaryRevision != nil
    )
  }

  func recordSync(_ scope: SyncScope) throws {
    var state = try scopedState(scope)
    state.lastSync = now()
    try saveScoped(state, scope: scope)
  }

  func scopedSnapshot(
    _ scope: SyncScope, author: UUID, failed: Set<UUID>, catchUpFailed: Bool
  ) throws -> SyncStateSnapshot {
    let state = try scopedState(scope)
    let pending = try Self.pendingLines(
      in: Self.replay(Data(contentsOf: url)), excluding: state.confirmed.union(state.conflicts),
      only: nil, author: author)
    var snapshot = SyncStateSnapshot(
      confirmed: state.confirmed, failed: failed.union(state.conflicts),
      pendingIDs: Set(pending.map(\.id)),
      catchUpFailed: catchUpFailed)
    if catchUpFailed || !state.conflicts.isEmpty {
      snapshot.passStatus = .failed
    } else if snapshot.aggregate != .failed, state.summaryRevision != nil || state.lastSync == nil {
      snapshot.passStatus = .waiting
    }
    return snapshot
  }
}
