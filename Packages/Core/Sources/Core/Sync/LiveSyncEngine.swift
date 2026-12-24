import Foundation

extension Journal {
  fileprivate func withEnrollment<T: Sendable>(
    _ scope: SyncScope, author: UUID, operation: @Sendable (isolated Journal) throws -> T
  ) throws -> T {
    if !scope.practice { _ = try realEnrollment(scope, author: author) }
    return try operation(self)
  }
}

actor LiveSyncEngine {
  let journal: Journal
  let scope: SyncScope
  let transport: any LiveSyncTransport
  let author: UUID
  private var active = true
  private var sharingEnded = false
  private var cleared = false
  private var journalOperations = 0
  private var drains: [CheckedContinuation<Void, Never>] = []
  private var failed: Set<UUID> = []
  private var catchUpFailed = false
  private var lastError: SyncFailure?
  private var skew = ClockSkewMonitor()
  private static let pageSize = 500

  init(journal: Journal, scope: SyncScope, transport: any LiveSyncTransport, author: UUID) {
    self.journal = journal
    self.scope = scope
    self.transport = transport
    self.author = author
  }

  func invalidate() async {
    active = false
    if journalOperations > 0 {
      await withCheckedContinuation { drains.append($0) }
    }
  }

  /// Drain disk operations on sign-out, without waiting for a stalled network response.
  private func withJournal<T: Sendable>(
    _ operation: @Sendable (isolated Journal) throws -> T
  ) async throws -> T {
    try checkActive()
    journalOperations += 1
    defer {
      journalOperations -= 1
      if journalOperations == 0 {
        for drain in drains { drain.resume() }
        drains.removeAll()
      }
    }
    return try await journal.withEnrollment(scope, author: author, operation: operation)
  }

  func prepare() async throws {
    _ = try await withJournal { try $0.prepareSharing() }
  }

  func events() async throws -> [CareEvent] {
    try await withJournal { try $0.load() }
  }

  func widgetState() async throws -> (events: [CareEvent], hasPendingUploads: Bool) {
    try await withJournal { [scope, author] in try $0.scopedWidgetState(scope, author: author) }
  }

  func knownTimes() async throws -> WidgetSnapshot? {
    try await withJournal { [scope] in try $0.knownTimes(scope) }
  }

  func appendPractice(_ event: CareEvent) async throws -> AppendOutcome {
    guard !sharingEnded, event.by == author else { throw SyncFailure.unauthorized }
    return try await withJournal { [scope] in try $0.appendPractice(event, scope: scope) }
  }

  private func checkActive() throws {
    guard active, !Task.isCancelled else { throw CancellationError() }
  }

  func snapshot() async throws -> SyncStateSnapshot {
    if sharingEnded { return .ended }
    var snapshot = try await withJournal { [scope, author, failed, catchUpFailed] in
      try $0.scopedSnapshot(scope, author: author, failed: failed, catchUpFailed: catchUpFailed)
    }
    if lastError != nil { snapshot.passStatus = .failed }
    return snapshot
  }

  func diagnostics() async throws -> SyncDiagnostics {
    let snapshot = try await snapshot()
    let (state, timeline) = try await withJournal { [scope] journal in
      try (journal.scopedState(scope), Timeline(events: journal.load(), now: Date()))
    }
    return SyncDiagnostics(
      lastSync: state.lastSync, pendingCount: snapshot.pendingCount,
      localOnlyCount: snapshot.localOnlyCount, heldCount: timeline.heldCount,
      integrityConflictCount: state.conflicts.count, lastErrorCode: lastError?.rawValue,
      serverMaybePaused: lastError == .unavailable, clockSkewWarning: skew.warning,
      status: snapshot.aggregate)
  }

  func receive(_ row: SyncRow, scope source: SyncScope) async throws {
    guard active, !sharingEnded, source == scope else { return }
    guard Journal.remoteID(row.line) == row.cursor.id else { throw SyncFailure.invalidResponse }
    _ = try await withJournal { [scope] in try $0.mergeScoped([row.line], scope: scope) }
  }

  private func canSynchronize() async throws -> Bool {
    try checkActive()
    if !sharingEnded {
      do {
        let status = try await transport.membership(logID: scope.logID)
        try checkActive()
        guard status != .pending else { throw SyncFailure.unauthorized }
        sharingEnded = status == .none
      } catch {
        try checkActive()
        lastError = SyncFailure.classify(error)
        catchUpFailed = true
        return false
      }
    }
    if sharingEnded {
      if !cleared {
        try await withJournal { [scope] in try $0.clearSyncState(scope) }
        cleared = true
      }
      return false
    }
    return true
  }

  private func refresh() async throws -> SyncFailure? {
    do {
      try await catchUp()
      catchUpFailed = false
      return nil
    } catch {
      try checkActive()
      catchUpFailed = true
      return SyncFailure.classify(error, fallback: .invalidResponse)
    }
  }

  func runPass(only eligible: Set<UUID>?) async throws -> SyncStateSnapshot {
    guard try await canSynchronize() else { return try await snapshot() }
    if !scope.practice, let failure = try await refresh() {
      lastError = failure
      return try await snapshot()
    }
    let outgoing = try await withJournal { [scope, author] in
      try $0.scopedPending(scope, author: author, only: eligible)
    }
    var errorCode: SyncFailure?
    let ids = outgoing.joined().map(\.id)
    do {
      try await upload(outgoing)
      failed.subtract(ids)
    } catch {
      try checkActive()
      failed.formUnion(ids)
      errorCode = SyncFailure.classify(error, fallback: .invalidResponse)
    }
    // Read our own entries back too: only then does this phone know everything the server has.
    if scope.practice || (!ids.isEmpty && errorCode == nil), let failure = try await refresh() {
      errorCode = failure
    }
    if !catchUpFailed {
      do {
        try await putSummaryIfDirty()
      } catch {
        try checkActive()
        errorCode = SyncFailure.classify(error, fallback: .invalidResponse)
      }
    }
    try checkActive()
    lastError = errorCode
    if errorCode == nil { try await withJournal { [scope] in try $0.recordSync(scope) } }
    return try await snapshot()
  }

  /// At most 100 lines a request keeps the ID read-back query well below URL limits.
  private func upload(_ outgoing: [[Journal.PendingLine]]) async throws {
    for batch in outgoing {
      try checkActive()
      let receipt = try await transport.upload(batch.map(\.line), scope: scope)
      let arrival = Date()
      try checkActive()
      guard receipt.scope == scope else { throw SyncFailure.invalidResponse }
      let ids = receipt.storedLines.compactMap(Journal.remoteID)
      guard ids.count == batch.count, Set(ids) == Set(batch.map(\.id)) else {
        throw SyncFailure.invalidResponse
      }
      _ = try await withJournal { [scope] in try $0.mergeScoped(receipt.storedLines, scope: scope) }
      if let time = receipt.serverTime { skew.record(serverTime: time, arrival: arrival) }
    }
  }

  private func catchUp() async throws {
    let cursor = try await withJournal { [scope] in try $0.scopedState(scope).cursor }
    let since = cursor?.createdAt.addingTimeInterval(-5)
    var after: SyncCursor?
    while true {
      try checkActive()
      let page = try await transport.page(
        scope: scope, since: since, after: after, limit: Self.pageSize)
      try checkActive()
      guard page.scope == scope, page.rows.count <= Self.pageSize else {
        throw SyncFailure.invalidResponse
      }
      for row in page.rows {
        guard Journal.remoteID(row.line) == row.cursor.id,
          after.map({ $0 < row.cursor }) != false,
          since.map({ $0 <= row.cursor.createdAt }) != false
        else { throw SyncFailure.invalidResponse }
        after = row.cursor
      }
      if !page.rows.isEmpty {
        _ = try await withJournal { [scope, after] in
          try $0.mergeScoped(page.rows.map(\.line), scope: scope, cursor: after)
        }
      }
      if page.rows.count < Self.pageSize { return }
    }
  }

  private func putSummaryIfDirty() async throws {
    let dirty = try await withJournal { [scope] in
      try $0.scopedSummary(scope)
    }
    guard let (summary, revision) = dirty else { return }
    try checkActive()
    try await transport.putSummary(summary, scope: scope)
    try checkActive()
    try await withJournal { [scope] in try $0.finishSummary(scope, revision: revision) }
  }
}
