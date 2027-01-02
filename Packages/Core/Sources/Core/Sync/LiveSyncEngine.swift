import Foundation

extension Journal {
  fileprivate func withEnrollment<T: Sendable>(
    _ scope: SyncScope, author: UUID, operation: @Sendable (isolated Journal) throws -> T
  ) throws -> T {
    _ = try realEnrollment(scope, author: author)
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
  private var owesBox = false
  /// When the log took each upload of this pass, by this phone's clock.
  private var arrivals: [UUID: Date] = [:]

  init(
    journal: Journal, scope: SyncScope, transport: any LiveSyncTransport, author: UUID
  ) {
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

  func history() async throws -> (events: [CareEvent], newerEntries: NewerEntries) {
    try await withJournal { try $0.loadWithNewerEntries() }
  }

  func knownWidget() async throws -> KnownWidget? {
    try await withJournal { [scope] in try $0.knownWidget(scope) }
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
    snapshot.summaryPending = owesBox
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
      integrityConflictCount: state.conflictCount,
      unreadableCount: state.unreadable.count, lastErrorCode: lastError?.rawValue,
      serverMaybePaused: lastError == .unavailable, clockSkewWarning: skew.warning,
      status: snapshot.aggregate)
  }

  private func canSynchronize() async throws -> Bool {
    try checkActive()
    do {
      if !sharingEnded {
        let status = try await Report.timed(.checkMembership) {
          try await transport.membership(scope: scope)
        }
        try checkActive()
        guard status != .pending else { throw SyncFailure.unauthorized }
        sharingEnded = status == .none
      }
      if !sharingEnded {
        try await Report.timed(.checkKey) { try await transport.checkKey(scope: scope) }
        try checkActive()
        return true
      }
    } catch {
      try checkActive()
      lastError = SyncFailure.classify(error)
      catchUpFailed = true
      return false
    }
    if !cleared {
      try await withJournal { [scope] in try $0.clearSyncState(scope) }
      cleared = true
    }
    return false
  }

  private func refresh() async throws -> SyncFailure? {
    do {
      try await catchUp()
      catchUpFailed = false
      return nil
    } catch {
      try checkActive()
      catchUpFailed = true
      return explained(error)
    }
  }

  /// What isn't about the network or the server happened in the journal, and its name ends here.
  private func explained(_ error: any Error) -> SyncFailure {
    if !(error is SyncFailure || error is URLError) { Report.problem(.mergeEntries, error) }
    return SyncFailure.classify(error, fallback: .invalidResponse)
  }

  func runPass(
    only eligible: Set<UUID>?, readsOnly: Bool
  ) async throws -> SyncStateSnapshot {
    guard try await canSynchronize() else { return try await snapshot() }
    lastError = try await refresh()
    guard lastError == nil, !readsOnly else { return try await snapshot() }
    var sent: [Sent] = []
    var failure = try await send(eligible, sent: &sent)
    // Only reading an upload back confirms it.
    if !sent.isEmpty, let missed = try await refresh() { failure = failure ?? missed }
    if !catchUpFailed {
      failure = try await settle(sent) ?? failure
      if !catchUpFailed { failure = try await putOwedBox() ?? failure }
    }
    try checkActive()
    lastError = failure
    if failure == nil {
      try await Report.timed(.saveSyncState) {
        try await withJournal { [scope] in try $0.recordSync(scope) }
      }
    }
    return try await snapshot()
  }

}

/// The steps of a pass.
extension LiveSyncEngine {
  private struct Sent {
    let upload: OutgoingUpload
    let answer: UploadAnswer
  }

  /// Each upload once. What didn't arrive goes up again in a later pass, under the same ID.
  private func send(_ eligible: Set<UUID>?, sent: inout [Sent]) async throws -> SyncFailure? {
    let waiting = try await Report.timed(.findUnsent) {
      try await withJournal { [scope, author] in
        try $0.scopedPending(scope, author: author, only: eligible)
      }
    }
    guard !waiting.entries.isEmpty else { return nil }
    var ids = Set(waiting.entries.joined().flatMap(Journal.sentIDs))
    do {
      let packed = try await Report.timed(.encrypt) {
        Report.size(.entries, waiting.entries.count)
        return try await transport.pack(
          waiting.entries, unreadable: waiting.unreadable, scope: scope)
      }
      try checkActive()
      if !packed.kept.isEmpty {
        let kept = Set(packed.kept.joined().flatMap(Journal.sentIDs))
        try await withJournal { [scope] in try $0.keepHere(kept, scope) }
        ids.subtract(kept)
      }
      for upload in packed.uploads {
        // Several uploads: this phone publishes after it has read them all back.
        let isAlone = packed.uploads.count == 1
        // Every request directly follows a disk operation, and each of those checks the receipt.
        let (seen, widget) = try await withJournal { [scope] journal in
          let sending = Set(upload.entries.joined().flatMap(Journal.sentIDs))
          return try (
            journal.scopedState(scope).cursor?.id,
            isAlone ? journal.widgetContent(scope, sending: sending) : nil
          )
        }
        let answer = try await Report.timed(.upload) {
          try await transport.send(upload, seen: seen, widget: widget, scope: scope)
        }
        try checkActive()
        if !answer.wasThere { arrivals[upload.id] = Date() }
        sent.append(Sent(upload: upload, answer: answer))
      }
      failed.subtract(ids)
      return nil
    } catch {
      try checkActive()
      failed.formUnion(ids)
      return explained(error)
    }
  }

  /// Looks once from the log's start for an upload that is there and was never read, then gives up.
  private func settle(_ sent: [Sent]) async throws -> SyncFailure? {
    for item in sent where item.answer.tookWidgetBox {
      try await withJournal { [scope] in try $0.finishBox(item.upload.id, scope) }
    }
    let uploads = sent.filter(\.answer.wasThere).map(\.upload)
    guard !uploads.isEmpty else { return nil }
    let again = try await withJournal { [scope, author] in
      try $0.startOver(for: uploads, scope: scope, author: author)
    }
    guard again else { return nil }
    if let failure = try await refresh() { return failure }
    _ = try await withJournal { [scope, author] in
      try $0.startOver(for: uploads, scope: scope, author: author)
    }
    return nil
  }

  private func catchUp() async throws {
    let start = try await withJournal { [scope] in try $0.scopedState(scope).cursor }
    let arrived = try await Report.timed(.download) {
      let arrived = try await transport.read(scope: scope, after: start)
      Report.size(.uploads, arrived.uploads.count)
      return arrived
    }
    try checkActive()
    var cursor = start
    for upload in arrived.uploads {
      guard cursor.map({ $0 < upload.position }) != false else { throw SyncFailure.invalidResponse }
      cursor = upload.position
      if let arrival = arrivals.removeValue(forKey: upload.position.id) {
        skew.record(serverTime: upload.position.createdAt, arrival: arrival)
      }
    }
    _ = try await Report.timed(.merge) {
      try await withJournal { [scope, author] in
        try $0.mergeScoped(arrived, scope: scope, author: author)
      }
    }
    if arrived.needsUpdate { throw SyncFailure.needsUpdate }
  }

  private func putOwedBox() async throws -> SyncFailure? {
    do {
      for attempt in 0...1 {
        let owed = try await withJournal { [scope] in try $0.owedBox(scope) }
        owesBox = owed != nil
        guard let (upload, content) = owed else { return nil }
        let answer = try await Report.timed(.sendWidgetData) {
          try await transport.putWidgetBox(content, through: upload, scope: scope)
        }
        if answer == .done {
          try checkActive()
          try await withJournal { [scope] in try $0.finishBox(upload, scope) }
          owesBox = false
          return nil
        }
        try checkActive()
        if attempt == 0, let failure = try await refresh() { return failure }
      }
    } catch {
      // Every entry is through by now. The box stays owed for the next pass.
      try checkActive()
      owesBox = !SyncFailure.classify(error).needsSomeone
    }
    return nil
  }
}
