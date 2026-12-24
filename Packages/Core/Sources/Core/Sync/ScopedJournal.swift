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
    let prefix = scope.practice ? "live" : "live-real"
    return url.deletingLastPathComponent()
      .appendingPathComponent(
        "\(prefix)-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
  }

  func requireScope(_ scope: SyncScope) throws {
    try requireSharing()
    guard scope.practice == isolatedPractice else { throw SyncSessionError.realDataBlocked }
  }

  func realEnrollment(_ scope: SyncScope, author: UUID) throws -> JoinReceipt {
    guard !scope.practice,
      let receipt = try joinReceipt(logID: scope.logID, joinID: author, scope: scope),
      receipt.completed
    else { throw SyncSessionError.realDataBlocked }
    return receipt
  }

  // Store the cutoff in the receipt, not the disposable sync checkpoint. A later Undo
  // can contain the original text, so exclude future events for these roots as well.
  func removedRoots(_ choice: JoinChoice) throws -> Set<UUID> {
    guard choice == .add else { return [] }
    let events = try Self.replay(verifiedJournalBytes()).events
    let timeline = Timeline(events: events, now: now())
    return Set(
      events.compactMap { event in
        guard case .correction(let id, nil, _) = event.kind,
          timeline.correctionTarget(id)?.hidden != false
        else { return nil }
        return id
      })
  }

  /// Call after invalidating the session. Keep entries, archives and join receipts.
  public func clearSyncState(_ scope: SyncScope) throws {
    try requireScope(scope)
    guard try existingSharingDirectory() else { return }
    let file = scopedURL(scope)
    if try verifiedSidecar(file) != nil {
      try FileManager.default.removeItem(at: file)
      guard try verifiedSidecar(file) == nil else { throw JournalError.verificationFailed }
    }
  }

  func scopedState(_ scope: SyncScope) throws -> ScopedSyncState {
    try requireScope(scope)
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

  /// The server stores a request whole or not at all. Keep each entry's lines in one request, so
  /// another device never sees a start without its stop.
  func scopedPending(
    _ scope: SyncScope, author: UUID, only: Set<UUID>?, limit: Int = 100
  ) throws -> [[PendingLine]] {
    var state = try scopedState(scope)
    let pending = try candidates(scope, state: state, author: author, only: only)
    if !pending.lines.isEmpty && state.summaryRevision == nil {
      state.summaryRevision = UUID()
      try saveScoped(state, scope: scope)
    }
    var order: [UUID] = []
    var entries: [UUID: [PendingLine]] = [:]
    for line in pending.lines {
      let entry = pending.owners[line.id] ?? line.id
      if entries[entry] == nil { order.append(entry) }
      entries[entry, default: []].append(line)
    }
    var requests: [[PendingLine]] = []
    for lines in order.compactMap({ entries[$0] }) {
      if let last = requests.last, last.count + lines.count <= limit {
        requests[requests.count - 1] += lines
      } else {
        for start in stride(from: 0, to: lines.count, by: limit) {
          requests.append(Array(lines[start..<min(start + limit, lines.count)]))
        }
      }
    }
    return requests
  }

  @discardableResult
  func mergeScoped(_ lines: [String], scope: SyncScope, cursor: SyncCursor? = nil) throws -> Int {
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
    } else if changed || lines.isEmpty {
      try saveScoped(state, scope: scope)
    }
    return merged.conflicts.count
  }

  func scopedSummary(_ scope: SyncScope) throws -> (SyncSummary, UUID)? {
    let state = try scopedState(scope)
    guard let revision = state.summaryRevision, let stamp = state.summaryStamp
    else { return nil }
    let timeline = try confirmedTimeline(state)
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

  // Unrelated pending uploads do not block retries of the last verified projection.
  private func confirmedTimeline(_ state: ScopedSyncState) throws -> Timeline {
    let history = try Self.replay(verifiedJournalBytes())
    return Timeline(events: history.events.filter { state.confirmed.contains($0.id) }, now: now())
  }

  /// What the server held when this phone last caught up, in the terms a widget reads.
  func knownTimes(_ scope: SyncScope) throws -> WidgetSnapshot? {
    let state = try scopedState(scope)
    // Until our own times are published, the server still shows older ones.
    guard let caughtUp = state.cursor?.createdAt, state.summaryRevision == nil else { return nil }
    let summary = try Summary(timeline: confirmedTimeline(state))
    return WidgetSnapshot(
      serverFeed: summary.lastFeedStart, serverDiaper: summary.lastDiaper?.date,
      changedAt: caughtUp)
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
    let pending = try candidates(scope, state: state, author: author, only: nil)
    var snapshot = SyncStateSnapshot(
      confirmed: state.confirmed, failed: failed.union(state.conflicts),
      pendingIDs: Set(pending.lines.map(\.id)),
      catchUpFailed: catchUpFailed)
    snapshot.localOnlyCount = pending.localOnly
    if !scope.practice {
      snapshot.pendingEntryCount = Set(pending.lines.map { pending.owners[$0.id] ?? $0.id }).count
    }
    if catchUpFailed || !state.conflicts.isEmpty {
      snapshot.passStatus = .failed
    } else if snapshot.aggregate != .failed, state.summaryRevision != nil || state.lastSync == nil {
      snapshot.passStatus = .waiting
    }
    return snapshot
  }

  private struct Candidates {
    let lines: [PendingLine]
    var localOnly = 0
    /// Event to entry.
    var owners: [UUID: UUID] = [:]
  }

  private func candidates(
    _ scope: SyncScope, state: ScopedSyncState, author: UUID, only: Set<UUID>?
  ) throws -> Candidates {
    let history = try Self.replay(verifiedJournalBytes())
    var excluded = state.confirmed.union(state.conflicts)
    if scope.practice {
      return try Candidates(
        lines: Self.pendingLines(in: history, excluding: excluded, only: only, author: author))
    }
    let receipt = try realEnrollment(scope, author: author)
    guard let roots = receipt.removedRoots else { throw SyncSessionError.realDataBlocked }
    let entries = Timeline.index(history.events).histories
    let timeline = Timeline(events: history.events, now: now())
    var owners: [UUID: UUID] = [:]
    var eligible = Set<UUID>()
    var localOnly = Set<UUID>()
    // Unknown records cannot prove which root they belong to, even on an ID collision.
    for line in history.lines where line.events == nil {
      if let text = String(data: line.bytes, encoding: .utf8), let id = Self.remoteID(text) {
        excluded.insert(id)
      }
    }
    excluded.formUnion(SyncSession.practiceSeedIDs)
    let privateRoots = roots.union(SyncSession.practiceSeedIDs)
    for (id, entry) in entries where !privateRoots.contains(id) {
      if let rootAuthor = entry.root.by, rootAuthor != author, !state.confirmed.contains(id) {
        localOnly.insert(id)
        continue
      }
      // A running timer stays here until it's stopped, and so does the undo that reopened it.
      // Removing a reopened session still has to reach the finished copy others hold.
      let running = timeline.correctionTarget(id).flatMap { $0.value.isRunning ? $0 : nil }
      if let running, !running.hidden || !state.confirmed.contains(id) { continue }
      let waiting = entry.all.filter { !excluded.contains($0.id) }
      let own = waiting.filter { $0.by == nil || $0.by == author }.map(\.id)
      if own.count < waiting.count {
        localOnly.insert(id)
        // Without its earlier parts others would see half of it, like a feed that never ends.
        if !state.confirmed.contains(id) { continue }
      }
      // All of an entry or none: a stop still being verified holds back its start.
      guard only.map({ $0.isSuperset(of: own) }) != false else { continue }
      eligible.formUnion(own)
      for event in own { owners[event] = id }
    }
    let lines = try Self.pendingLines(in: history, excluding: excluded, only: eligible)
    return Candidates(lines: lines, localOnly: localOnly.count, owners: owners)
  }
}
