import Foundation

/// Real entries sync once this phone creates or joins a shared log. Every phone starts off.
public enum SyncPolicy {
  #if DEBUG
    /// Tests turn this off to cover the practice code that remains until its cleanup.
    @TaskLocal public static var realDataOverride: Bool = true
    public static var realDataEnabled: Bool { realDataOverride }
  #else
    public static let realDataEnabled = true
  #endif
}

public enum SyncSessionError: Error, Equatable { case realDataBlocked }

public actor SyncSession {
  public static let youID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
  public static let partnerID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
  public nonisolated let journal: Journal
  public nonisolated let caregiverID: UUID
  private let transport: any SyncTransport
  private let live: LiveSyncEngine?
  private let isPractice: Bool
  private var cursor: SyncCursor?
  private var failed: Set<UUID> = []
  private var catchUpFailed = false
  private var prepared = false
  private var tail: Task<SyncStateSnapshot, Error>?
  private var passes: [UUID: Task<SyncStateSnapshot, Error>] = [:]
  private var invalidated = false

  private static let seeds = [
    CareEvent(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000011")!,
      date: Date(timeIntervalSince1970: 1_767_582_000), kind: .bottle(amount: nil), by: partnerID),
    CareEvent(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000012")!,
      date: Date(timeIntervalSince1970: 1_767_582_600), kind: .diaper(.wet), by: partnerID),
  ]

  static let practiceSeedIDs = Set(seeds.map(\.id))

  private init(
    directory: URL, transport: any SyncTransport, caregiverID: UUID, isPractice: Bool,
    readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil
  ) throws {
    guard directory.isFileURL else { throw JournalError.invalidLocation }
    // The unscoped demo transport cannot verify enrollment, even in QA.
    guard isPractice else { throw SyncSessionError.realDataBlocked }
    self.journal = Journal(
      practiceURL: directory.appendingPathComponent("PracticeJournal/events.jsonl"),
      readBack: readBack)
    self.isPractice = isPractice
    self.transport = transport
    self.caregiverID = caregiverID
    self.live = nil
  }

  private init(
    journal: Journal, transport: any LiveSyncTransport, scope: SyncScope, caregiverID: UUID
  ) throws {
    guard journal.isolatedPractice == scope.practice, scope.practice || SyncPolicy.realDataEnabled
    else {
      throw SyncSessionError.realDataBlocked
    }
    self.journal = journal
    self.transport = transport
    self.caregiverID = caregiverID
    self.isPractice = journal.isolatedPractice
    self.live = LiveSyncEngine(
      journal: journal, scope: scope, transport: transport, author: caregiverID)
  }

  public static func live(
    journal: Journal, transport: any LiveSyncTransport, scope: SyncScope, caregiverID: UUID
  ) throws -> SyncSession {
    try SyncSession(journal: journal, transport: transport, scope: scope, caregiverID: caregiverID)
  }

  public static func practice(
    directory: URL, transport: any SyncTransport, caregiverID: UUID = youID
  ) throws -> SyncSession {
    try SyncSession(
      directory: directory, transport: transport, caregiverID: caregiverID, isPractice: true)
  }

  static func practice(
    directory: URL, transport: any SyncTransport, caregiverID: UUID = youID,
    readBack: @escaping @Sendable (URL, UInt64) throws -> Data
  ) throws -> SyncSession {
    try SyncSession(
      directory: directory, transport: transport, caregiverID: caregiverID, isPractice: true,
      readBack: readBack)
  }

  public static func real(
    directory: URL, transport: any SyncTransport, caregiverID: UUID = youID
  ) throws -> SyncSession {
    try SyncSession(
      directory: directory, transport: transport, caregiverID: caregiverID, isPractice: false)
  }

  public nonisolated func attribution(for author: UUID?) -> String? {
    Attribution.name(for: author, caregiverID: caregiverID, names: [Self.partnerID: "Partner"])
  }

  public func prepare() async throws {
    guard !invalidated else { throw CancellationError() }
    guard !prepared else { return }
    if let live {
      try await live.prepare()
    } else if isPractice {
      try await journal.seedPracticeIfEmpty(Self.practiceSeedLines())
    }
    prepared = true
  }

  static func practiceSeedLines() throws -> [String] {
    try seeds.map {
      guard let line = String(data: try Journal.line(for: $0), encoding: .utf8) else {
        throw JournalError.corrupted
      }
      return line
    }
  }

  public func snapshot() async throws -> SyncStateSnapshot {
    if let live { return try await live.snapshot() }
    return try await journal.syncSnapshot(failed: failed, catchUpFailed: catchUpFailed)
  }

  public func diagnostics() async throws -> SyncDiagnostics {
    if let live { return try await live.diagnostics() }
    let state = try await snapshot()
    return SyncDiagnostics(pendingCount: state.pendingCount, status: state.aggregate)
  }

  /// Route live UI reads and writes through the same sign-out barrier as network callbacks.
  public func liveEvents() async throws -> [CareEvent] {
    try await liveHistory().events
  }

  public func liveHistory() async throws -> (events: [CareEvent], newerEntries: NewerEntries) {
    guard let live else { throw SyncFailure.unauthorized }
    return try await live.history()
  }

  public func practiceWidgetState() async throws -> (events: [CareEvent], hasPendingUploads: Bool) {
    guard let live, isPractice else { throw SyncSessionError.realDataBlocked }
    return try await live.widgetState()
  }

  /// For `WidgetSnapshot.showing(server:known:shared:local:phone:)`.
  public func knownWidget() async throws -> (times: WidgetSnapshot, shared: UUID?)? {
    guard let live, !isPractice else { throw SyncSessionError.realDataBlocked }
    return try await live.knownWidget()
  }

  public func appendPractice(_ event: CareEvent) async throws -> AppendOutcome {
    guard let live, isPractice else { throw SyncSessionError.realDataBlocked }
    return try await live.appendPractice(event)
  }

  public func invalidate() async {
    invalidated = true
    for pass in passes.values { pass.cancel() }
    await live?.invalidate()
  }

  /// Run each caller's verified batch after the preceding pass, even across actor suspension.
  /// A caller whose time runs out can end its own pass. The others in the queue go on.
  @discardableResult
  public func synchronize(
    only verified: Set<UUID>? = nil, cancelPassOnCancellation: Bool = false
  ) async throws -> SyncStateSnapshot {
    guard !invalidated else { throw CancellationError() }
    if cancelPassOnCancellation { try Task.checkCancellation() }
    let previous = tail
    let id = UUID()
    let task = Task {
      _ = await previous?.result
      try Task.checkCancellation()
      return try await runPass(only: verified)
    }
    passes[id] = task
    tail = task
    defer {
      passes[id] = nil
      if tail == task { tail = nil }
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      if cancelPassOnCancellation { task.cancel() }
    }
  }

  private func runPass(only verified: Set<UUID>?) async throws -> SyncStateSnapshot {
    try await prepare()
    if let live { return try await live.runPass(only: verified) }
    let outgoing = try await journal.pendingLines(only: verified)
    let attempted = Set(outgoing.map(\.id))
    if !outgoing.isEmpty {
      do {
        let ack = try await transport.upload(outgoing.map(\.line))
        try await journal.markConfirmed(Array(ack.intersection(attempted)))
        failed.subtract(attempted)
      } catch {
        failed.formUnion(attempted)
      }
    }
    do {
      let batch = try await transport.catchUp(after: cursor)
      let received = try await journal.mergeConfirmed(batch.lines)
      failed.subtract(received.matching)
      cursor = batch.cursor
      catchUpFailed = false
    } catch {
      catchUpFailed = true
    }
    return try await snapshot()
  }
}
