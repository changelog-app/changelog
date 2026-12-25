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
  /// Lines of entries that would look like someone's running timer. Tried again with later lines.
  var held: [String]?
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
  func removedRoots(_ choice: JoinChoice, inLog: Set<UUID>) throws -> Set<UUID> {
    guard choice == .add else { return [] }
    let events = try Self.replay(verifiedJournalBytes()).events
    let timeline = Timeline(events: events, now: now())
    return Set(
      events.compactMap { event in
        guard case .correction(let id, nil, _) = event.kind, !inLog.contains(id),
          timeline.correctionTarget(id)?.hidden != false
        else { return nil }
        return id
      })
  }

  /// Call after invalidating the session. Sharing stopped here: keep entries and archives.
  public func clearSyncState(_ scope: SyncScope) throws {
    try requireScope(scope)
    if !scope.practice {
      try stopSharing { $0.accountID == scope.accountID && $0.logID == scope.logID }
    }
    try clearCheckpoint(scope)
  }

  func clearCheckpoint(_ scope: SyncScope) throws {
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
    return try readScopedState(scope)
  }

  private func readScopedState(_ scope: SyncScope) throws -> ScopedSyncState {
    guard let bytes = try verifiedSidecar(scopedURL(scope)) else { return ScopedSyncState() }
    return try JSONDecoder().decode(ScopedSyncState.self, from: bytes)
  }

  /// Local history only. Does not prepare the journal, enable sharing, or contact the server.
  public func sharingHistory(_ scope: SyncScope, enrollment: UUID) throws -> SyncDiagnostics? {
    try requireScope(scope)
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(url) else { return nil }
    let state = try readScopedState(scope)
    let history = try Self.replay(bytes)
    let pending = try candidates(
      scope, state: state, author: enrollment, only: nil, history: history)
    let timeline = Timeline(events: history.events, now: now())
    return SyncDiagnostics(
      lastSync: state.lastSync, pendingCount: pending.count(in: scope),
      heldCount: timeline.heldCount + (state.held?.count ?? 0),
      integrityConflictCount: state.conflicts.count)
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
        requests.append(lines)
      }
    }
    return requests
  }

  @discardableResult
  func mergeScoped(
    _ lines: [String], scope: SyncScope, author: UUID, cursor: SyncCursor? = nil
  ) throws -> Int {
    var state = try scopedState(scope)
    let heldBefore = state.held
    let arrival =
      try scope.practice
      ? Arrival(ready: lines) : arrival(lines, state: &state, author: author)
    let merged = try mergeRecords(arrival.ready, scoped: true, adding: arrival.kept)
    guard merged.result.rejected == 0 else { throw SyncFailure.invalidResponse }
    let matches = Set(merged.matching)
    // Includes first-time echoes: a crash can leave verified journal bytes without a checkpoint.
    let changed =
      !matches.isSubset(of: state.confirmed) || !merged.conflicts.isSubset(of: state.conflicts)
    state.conflicts.formUnion(merged.conflicts)
    // The log has since taken an entry it refused from here.
    state.conflicts.subtract(matches.subtracting(merged.conflicts))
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
    } else if changed || lines.isEmpty || state.held != heldBefore {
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
    // The widget gets this time from the server in whole milliseconds, cut off.
    let micros = (caughtUp.timeIntervalSince1970 * 1_000_000).rounded()
    return WidgetSnapshot(
      serverFeed: summary.lastFeedStart, serverDiaper: summary.lastDiaper?.date,
      changedAt: Date(timeIntervalSince1970: (micros / 1000).rounded(.down) / 1000))
  }

  /// The log won't take this entry. One conflict keeps all of it on this phone.
  func keepHere(_ id: UUID, _ scope: SyncScope) throws {
    var state = try scopedState(scope)
    state.conflicts.insert(id)
    try saveScoped(state, scope: scope)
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
    if !scope.practice {
      snapshot.pendingEntryCount = pending.count(in: scope)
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
    /// Event to entry.
    var owners: [UUID: UUID] = [:]

    func count(in scope: SyncScope) -> Int {
      scope.practice ? lines.count : Set(lines.map { owners[$0.id] ?? $0.id }).count
    }
  }

  private func candidates(
    _ scope: SyncScope, state: ScopedSyncState, author: UUID, only: Set<UUID>?,
    history: Replay? = nil
  ) throws -> Candidates {
    let history = try history ?? Self.replay(verifiedJournalBytes())
    if scope.practice {
      return try Candidates(
        lines: Self.pendingLines(
          in: history, excluding: state.confirmed.union(state.conflicts), only: only,
          author: author))
    }
    let receipt = try realEnrollment(scope, author: author)
    guard let roots = receipt.removedRoots else { throw SyncSessionError.realDataBlocked }
    let entries = Timeline.index(history.events).histories
    let timeline = Timeline(events: history.events, now: now())
    var owners: [UUID: UUID] = [:]
    var eligible = Set<UUID>()
    var unusable = state.conflicts
    // Unknown records cannot prove which root they belong to, even on an ID collision.
    for line in history.lines where line.events == nil {
      if let text = String(data: line.bytes, encoding: .utf8), let id = Self.remoteID(text) {
        unusable.insert(id)
      }
    }
    let privateRoots = roots.union(SyncSession.practiceSeedIDs)
    for (id, entry) in entries where !privateRoots.contains(id) {
      // A running timer stays here until it's stopped, and so does the undo that reopened it.
      // Removing a reopened session still has to reach the finished copy others hold.
      // What was removed before the log ever had it has no reason to leave.
      let target = timeline.correctionTarget(id)
      let removed = target?.hidden == true
      if removed ? !state.confirmed.contains(id) : target?.value.isRunning == true { continue }
      let events = Set(entry.all.map(\.id))
      // Part of it differs from the log's copy or can't be read: the rest makes no sense alone.
      guard events.isDisjoint(with: unusable) else { continue }
      // Whoever logged it: this phone may bring entries from an earlier shared log.
      let waiting = events.subtracting(state.confirmed)
      // All of an entry or none: a stop still being verified holds back its start.
      guard only.map({ $0.isSuperset(of: waiting) }) != false else { continue }
      eligible.formUnion(waiting)
      for event in waiting { owners[event] = id }
    }
    let lines = try Self.pendingLines(in: history, excluding: [], only: eligible)
    return Candidates(lines: lines, owners: owners)
  }
}
