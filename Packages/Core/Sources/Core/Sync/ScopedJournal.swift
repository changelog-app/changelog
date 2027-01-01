import Foundation

extension Journal {
  private func scopedURL(_ scope: SyncScope) -> URL {
    url.deletingLastPathComponent()
      .appendingPathComponent(
        "live-log-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
  }

  func realEnrollment(_ scope: SyncScope, author: UUID) throws -> JoinReceipt {
    guard let receipt = try joinReceipt(logID: scope.logID, joinID: author, scope: scope),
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
    try requireSharing()
    try stopSharing { $0.accountID == scope.accountID && $0.logID == scope.logID }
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
    try requireSharing()
    try prepareFile()
    return try readScopedState(scope)
  }

  private func readScopedState(_ scope: SyncScope) throws -> ScopedSyncState {
    guard let bytes = try verifiedSidecar(scopedURL(scope)) else { return ScopedSyncState() }
    return try JSONDecoder().decode(ScopedSyncState.self, from: bytes)
  }

  /// Local history only. Does not prepare the journal, enable sharing, or contact the server.
  public func sharingHistory(_ scope: SyncScope, enrollment: UUID) throws -> SyncDiagnostics? {
    try requireSharing()
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(url) else { return nil }
    let state = try readScopedState(scope)
    let history = try Self.replay(bytes)
    let pending = try candidates(
      scope, state: state, author: enrollment, only: nil, history: history)
    let timeline = Timeline(events: history.events, now: now())
    return SyncDiagnostics(
      lastSync: state.lastSync, pendingCount: pending.count,
      heldCount: timeline.heldCount + (state.held?.count ?? 0),
      integrityConflictCount: state.conflictCount, unreadableCount: state.unreadable.count)
  }

  private func saveScoped(_ state: ScopedSyncState, scope: SyncScope) throws {
    try staged.replace(scopedURL(scope), with: JSONEncoder().encode(state))
  }

  /// What goes up next, each entry with all its lines: another device never sees a start without
  /// its stop. A change of birth date or sex goes like an entry.
  func scopedPending(
    _ scope: SyncScope, author: UUID, only: Set<UUID>?
  ) throws -> (entries: [[String]], unreadable: Set<UUID>) {
    let state = try scopedState(scope)
    let pending = try candidates(scope, state: state, author: author, only: only)
    var order: [UUID] = []
    var entries: [UUID: [String]] = [:]
    for line in pending.lines {
      let entry = pending.owners[line.id] ?? line.id
      if entries[entry] == nil { order.append(entry) }
      entries[entry, default: []].append(line.line)
    }
    var waiting = order.compactMap { entries[$0] }
    let details = try waitingBirthDetails(scope, author: author)
    if let details, state.kept.isDisjoint(with: details.ids) {
      waiting.append([try BirthDetailsLine.text(for: details)])
    }
    return (waiting, state.unreadable)
  }

  /// Birth details first, then the journal, then the position: stopped between any two, the same
  /// uploads come again and change nothing twice.
  @discardableResult
  func mergeScoped(
    _ arrived: ArrivedUploads, scope: SyncScope, author: UUID
  ) throws -> Int {
    try receiveBirthDetails(arrived, scope: scope, author: author)
    let before = try scopedState(scope)
    var state = before
    let lines = arrived.uploads.flatMap(\.entries)
    var conflicts = 0
    if !lines.isEmpty {
      let arrival = try arrival(lines, state: &state, author: author)
      let merged = try mergeRecords(arrival.ready, scoped: true, adding: arrival.kept)
      guard merged.result.rejected == 0 else { throw SyncFailure.invalidResponse }
      state.conflicts.formUnion(merged.conflicts)
      // Includes first-time echoes: a crash can leave verified journal bytes without a checkpoint.
      state.confirmed.formUnion(merged.matching)
      conflicts = merged.conflicts.count
    }
    state.note(arrived.uploads)
    if state != before { try saveScoped(state, scope: scope) }
    return conflicts
  }

  func keepHere(_ ids: Set<UUID>, _ scope: SyncScope) throws {
    var state = try scopedState(scope)
    state.kept.formUnion(ids)
    try saveScoped(state, scope: scope)
  }

  /// What an answer "there" means while the upload was never read. The first time the position goes,
  /// so the log is read again from its start. The second time its entries stay on this phone.
  /// An upload that didn't open is left for the next pass, which has another attempt.
  /// - Returns: True if the log must be read again.
  func startOver(
    for uploads: [OutgoingUpload], scope: SyncScope, author: UUID
  ) throws -> Bool {
    var state = try scopedState(scope)
    let waiting = try waitingBirthDetails(scope, author: author)?.ids ?? []
    let before = state
    var again = false
    for upload in uploads where !state.unreadable.contains(upload.id) {
      let missing = Set(upload.entries.joined().flatMap(Self.sentIDs)).filter { id in
        waiting.contains(id) || !state.confirmed.contains(id) && isEntry(id, in: upload)
      }
      guard !missing.isEmpty else { continue }
      if state.reread.insert(upload.id).inserted {
        again = true
      } else {
        state.kept.formUnion(missing)
      }
    }
    if again { (state.cursor, state.held) = (nil, nil) }
    if state != before { try saveScoped(state, scope: scope) }
    return again
  }

  private func isEntry(_ id: UUID, in upload: OutgoingUpload) -> Bool {
    upload.entries.joined().contains { Self.remoteID($0) == id }
  }

  /// The entry of a line, or the changes in one with birth details.
  static func sentIDs(_ line: String) -> [UUID] {
    if let id = remoteID(line) { return [id] }
    return BirthDetailsLine(line)?.ids ?? []
  }

  /// The box widgets still need from this phone, if it may send one.
  func owedBox(_ scope: SyncScope) throws -> (upload: UUID, content: WidgetContent)? {
    guard let upload = try scopedState(scope).owedBox, let content = try widgetContent(scope) else {
      return nil
    }
    return (upload, content)
  }

  func finishBox(_ upload: UUID, _ scope: SyncScope) throws {
    var state = try scopedState(scope)
    guard state.owedBox == upload else { return }
    state.owedBox = nil
    try saveScoped(state, scope: scope)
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
    let differing = state.conflicts.union(state.kept)
    var snapshot = SyncStateSnapshot(
      confirmed: state.confirmed.subtracting(differing), failed: failed.union(differing),
      pendingIDs: Set(pending.lines.map(\.id)),
      catchUpFailed: catchUpFailed)
    snapshot.pendingEntryCount = pending.count
    if catchUpFailed {
      snapshot.passStatus = .failed
    } else if snapshot.aggregate != .failed, state.lastSync == nil {
      snapshot.passStatus = .waiting
    }
    return snapshot
  }

  private struct Candidates {
    let lines: [PendingLine]
    /// Event to entry.
    var owners: [UUID: UUID] = [:]

    var count: Int { Set(lines.map { owners[$0.id] ?? $0.id }).count }
  }

  private func candidates(
    _ scope: SyncScope, state: ScopedSyncState, author: UUID, only: Set<UUID>?,
    history: Replay? = nil
  ) throws -> Candidates {
    let history = try history ?? pendingHistory(scoped: true)
    let receipt = try realEnrollment(scope, author: author)
    guard let roots = receipt.removedRoots else { throw SyncSessionError.realDataBlocked }
    let entries = Timeline.index(history.events).histories
    let timeline = Timeline(events: history.events, now: now())
    var owners: [UUID: UUID] = [:]
    var eligible = Set<UUID>()
    // A conflict goes up once, so that the log has both versions.
    var unusable = state.kept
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
      // Part of it can't go up or can't be read: the rest makes no sense alone.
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
