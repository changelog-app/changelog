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
  private var detailsFailed = false
  private let detailsLimit: Duration

  init(
    journal: Journal, scope: SyncScope, transport: any LiveSyncTransport, author: UUID,
    detailsLimit: Duration = .seconds(15)
  ) {
    self.journal = journal
    self.scope = scope
    self.transport = transport
    self.author = author
    self.detailsLimit = detailsLimit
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

  func history() async throws -> (events: [CareEvent], newerEntries: NewerEntries) {
    try await withJournal { try $0.loadWithNewerEntries() }
  }

  func widgetState() async throws -> (events: [CareEvent], hasPendingUploads: Bool) {
    try await withJournal { [scope, author] in try $0.scopedWidgetState(scope, author: author) }
  }

  func knownWidget() async throws -> (times: WidgetSnapshot, shared: UUID?)? {
    try await withJournal { [scope] in try $0.knownWidget(scope) }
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
    if detailsFailed { snapshot.summaryPending = true }
    return snapshot
  }

  func diagnostics() async throws -> SyncDiagnostics {
    let snapshot = try await snapshot()
    let (state, timeline) = try await withJournal { [scope] journal in
      try (journal.scopedState(scope), Timeline(events: journal.load(), now: Date()))
    }
    return SyncDiagnostics(
      lastSync: state.lastSync, pendingCount: snapshot.pendingCount,
      heldCount: timeline.heldCount + (state.held?.count ?? 0),
      integrityConflictCount: state.conflicts.count, lastErrorCode: lastError?.rawValue,
      serverMaybePaused: lastError == .unavailable, clockSkewWarning: skew.warning,
      status: snapshot.aggregate)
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
    var outgoing = try await waiting(eligible)
    var errorCode: SyncFailure?
    let ids = outgoing.joined().map(\.id)
    do {
      var oneByOne = false
      while try await !upload(outgoing, oneByOne: &oneByOne) {
        outgoing = try await waiting(eligible, limit: oneByOne ? 1 : 100)
      }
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
      // Every entry is through by now. A summary that isn't stays pending for the next pass.
      do { try await putSummaryIfDirty() } catch { try checkActive() }
    }
    try await exchangeBirthDetails()
    try checkActive()
    lastError = errorCode
    if errorCode == nil { try await withJournal { [scope] in try $0.recordSync(scope) } }
    return try await snapshot()
  }

  private func waiting(
    _ eligible: Set<UUID>?, limit: Int = 100
  ) async throws -> [[Journal.PendingLine]] {
    try await withJournal { [scope, author] in
      try $0.scopedPending(scope, author: author, only: eligible, limit: limit)
    }
  }

  /// False once the server refused a request. Another line has one of its IDs, or it holds an
  /// entry the log won't take: find that one alone. It stays here as a conflict, so look again at
  /// what may still go up.
  /// Every request directly follows a disk operation, and each of those checks the receipt.
  private func upload(
    _ outgoing: [[Journal.PendingLine]], oneByOne: inout Bool
  ) async throws -> Bool {
    // More than one request: this phone publishes after it has read them all back.
    var summary: SyncSummary?
    if outgoing.count == 1 {
      let ids = Set(outgoing[0].map(\.id))
      summary = try await withJournal { [scope] in try $0.uploadSummary(scope, sending: ids) }
    }
    for batch in outgoing {
      let receipt: SyncUploadReceipt
      do {
        let lines = batch.map(\.line)
        receipt =
          if let summary {
            try await transport.upload(lines, scope: scope, summary: summary)
          } else { try await transport.upload(lines, scope: scope) }
      } catch SyncFailure.refused {
        try checkActive()
        if oneByOne { try await withJournal { [scope] in try $0.keepHere(batch[0].id, scope) } }
        oneByOne = true
        return false
      }
      let arrival = Date()
      try checkActive()
      let ids = receipt.storedLines.compactMap(Journal.remoteID)
      guard receipt.scope == scope, !ids.isEmpty, ids.count == receipt.storedLines.count,
        Set(ids).count == ids.count, Set(ids).isSubset(of: batch.map(\.id))
      else { throw SyncFailure.invalidResponse }
      _ = try await withJournal { [scope, author] in
        try $0.mergeScoped(receipt.storedLines, scope: scope, author: author)
      }
      if let time = receipt.serverTime { skew.record(serverTime: time, arrival: arrival) }
      if ids.count < batch.count { return false }
    }
    return true
  }

  private func catchUp() async throws {
    let start = try await withJournal { [scope] in try $0.scopedState(scope).cursor }
    let page = try await transport.read(scope: scope, after: start)
    try checkActive()
    guard page.scope == scope else { throw SyncFailure.invalidResponse }
    var cursor = start
    for row in page.rows {
      guard Journal.remoteID(row.line) == row.cursor.id, cursor.map({ $0 < row.cursor }) != false
      else { throw SyncFailure.invalidResponse }
      cursor = row.cursor
    }
    guard !page.rows.isEmpty else { return }
    _ = try await withJournal { [scope, author, cursor] in
      try $0.mergeScoped(page.rows.map(\.line), scope: scope, author: author, cursor: cursor)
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

extension LiveSyncEngine {
  /// Entries go first and never fail with this. A request that hangs holds the next pass only until
  /// `detailsLimit`. A later pass tries again: the server decides about each change once.
  private func exchangeBirthDetails() async throws {
    guard !scope.practice else { return }
    let exchange = Task { try await readAndSendBirthDetails() }
    let limit = Task { [detailsLimit] in
      try await Task.sleep(for: detailsLimit)
      exchange.cancel()
    }
    defer { limit.cancel() }
    do {
      try await withTaskCancellationHandler {
        try await exchange.value
      } onCancel: {
        exchange.cancel()
      }
      detailsFailed = false
    } catch {
      try checkActive()
      detailsFailed = true
    }
  }

  private func readAndSendBirthDetails() async throws {
    try await receive(try await transport.birthDetails(scope: scope))
    let waiting = try await withJournal { [scope, author] in
      try $0.waitingBirthDetails(scope, author: author)
    }
    guard let waiting else { return }
    let row = try await transport.putBirthDetails(waiting, scope: scope)
    try await receive(row, sent: waiting)
  }

  private func receive(
    _ row: BirthDetailsRow, sent: WaitingBirthDetails? = nil
  ) async throws {
    try await withJournal { [scope, author] in
      try $0.receiveBirthDetails(row, sent: sent, scope: scope, author: author)
    }
  }
}
