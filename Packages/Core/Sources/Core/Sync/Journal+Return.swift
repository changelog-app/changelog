import Foundation

/// Sharing stopped on this phone. What it held then decides whether coming back to the same log
/// needs a new answer. No receipt exists meanwhile, so nothing can upload.
private struct StoppedSharing: Codable {
  let choice: JoinChoice
  let conflictCount: Int?
  /// Removed before sharing. They stay here whatever the next answer is.
  let removedRoots: Set<UUID>
  let events: Set<UUID>
  /// What the log held when the phone came back, except where this phone has other text.
  var inLog: Set<UUID>?
  var signIn: SignIn?

  /// Back by signing in, without a code. Only then is the answer tied to the exact entries.
  enum SignIn: String, Codable { case first, again }
}

public enum SharingReturn: Equatable, Sendable {
  /// This phone never shared this log.
  case first
  /// Nothing new here: sharing resumed.
  case resumed
  /// Something is new. Ask again after comparing with the log.
  case compare
  case choose(JoinSummary)
}

extension Journal {
  private func stoppedURL(_ scope: SyncScope) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(
      "stopped-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
  }

  private func stoppedSharing(_ scope: SyncScope) throws -> StoppedSharing? {
    guard try existingSharingDirectory(),
      let bytes = try verifiedSidecar(stoppedURL(scope))
    else { return nil }
    return try JSONDecoder().decode(StoppedSharing.self, from: bytes)
  }

  /// An answer covers one unbroken stretch: this account, this log, this caregiver ID, until
  /// sharing stops here.
  /// Sign-out, Leave, End and removal end it. A relaunch or an outage doesn't.
  /// - Parameter account: Someone still signed in keeps their own stretch.
  public func stopSharing(except account: UUID? = nil) throws {
    guard !isolatedPractice else { return }
    try stopSharing { $0.accountID != account }
  }

  /// - Parameter askAboutAll: Coming back then asks about everything the log lacks.
  func stopSharing(askAboutAll: Bool = false, where stops: (JoinReceipt) -> Bool) throws {
    try dropOpenBirthDetailsAnswer(where: stops)
    let receipts = try joinReceipts().filter { stops($0.receipt) }
    guard !receipts.isEmpty else { return }
    // An unreadable journal counts as all new: that asks again instead of uploading unasked.
    let known = askAboutAll ? nil : try? Self.replay(verifiedJournalBytes()).events.map(\.id)
    let events = Set(known ?? [])
    for (file, receipt) in receipts {
      // An interrupted answer never started sharing. Drop it, so that it's asked again.
      if receipt.completed, let account = receipt.accountID {
        let stopped = StoppedSharing(
          choice: receipt.choice, conflictCount: receipt.conflictCount,
          removedRoots: receipt.removedRoots ?? [], events: events)
        let scope = SyncScope(accountID: account, logID: receipt.logID)
        try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
      }
      try keepSharedBirthDetails(receipt)
      try FileManager.default.removeItem(at: file)
      guard try verifiedSidecar(file) == nil else { throw JournalError.verificationFailed }
    }
  }

  /// Coming back to a log this phone shared before, under the same or a new enrollment.
  /// - Parameter arrived: Everything in the log. Needed only after `.compare`.
  public func returnToLog(
    joinID: UUID, scope: SyncScope, arrived: ArrivedUploads? = nil
  ) throws -> SharingReturn {
    try requireSharing()
    try stopSharing { !$0.isAnswer(for: scope, as: joinID) }
    try forgetSignIn(scope)
    guard let stopped = try stoppedSharing(scope) else { return .first }
    return try resume(stopped, as: joinID, scope: scope, arrived: arrived)
  }

  /// Back to a log by signing in. A phone that never shared it compares too, so only entries
  /// the log lacks are asked about. Joining by code asks about everything here.
  /// - Parameter arrived: Everything in the log.
  /// - Returns: `.choose` with a count of 0 if a phone new to this log has nothing to add.
  public func returnBySignIn(
    joinID: UUID, scope: SyncScope, arrived: ArrivedUploads
  ) throws -> SharingReturn {
    try requireSharing()
    try prepareSharing()
    try stopSharing { !$0.isAnswer(for: scope, as: joinID) }
    var stopped =
      try stoppedSharing(scope)
      ?? StoppedSharing(
        choice: .add, conflictCount: nil, removedRoots: [], events: [], signIn: .first)
    if stopped.signIn != .first {
      stopped.signIn = .again
      return try resume(stopped, as: joinID, scope: scope, arrived: arrived)
    }
    stopped.inLog = same(arrived, as: try Self.replay(verifiedJournalBytes()))
    try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
    return .choose(try summary(stopped))
  }

  /// Ends an unfinished return by sign-in. What the phone knew before stays.
  private func forgetSignIn(_ scope: SyncScope) throws {
    guard var stopped = try stoppedSharing(scope), let signIn = stopped.signIn else { return }
    if signIn == .first { return try finishReturn(scope) }
    (stopped.signIn, stopped.inLog) = (nil, nil)
    try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
  }

  private func resume(
    _ stopped: StoppedSharing, as joinID: UUID, scope: SyncScope, arrived: ArrivedUploads?
  ) throws -> SharingReturn {
    var stopped = stopped
    let history = try Self.replay(verifiedJournalBytes())
    if !stopped.events.isSuperset(of: history.events.map(\.id)) {
      guard let arrived else { return .compare }
      stopped.inLog = same(arrived, as: history)
      try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
      let missing = try summary(stopped)
      if missing.count > 0 { return .choose(missing) }
    }
    if try !birthDetailsAnswerHolds(joinID: joinID, scope: scope) {
      try skipBirthDetails(joinID: joinID, scope: scope)
    }
    // The journal may have been archived meanwhile. Read the log from the start.
    try clearCheckpoint(scope)
    try markStretch()
    try record(
      JoinReceipt(
        logID: scope.logID, choice: stopped.choice, summary: nil, completed: true,
        conflictCount: stopped.conflictCount, accountID: scope.accountID, enrollmentID: joinID,
        removedRoots: arrived == nil ? stopped.removedRoots : try privateRoots(.add, scope: scope),
        startedAt: now()),
      joinID: joinID, scope: scope)
    try finishReturn(scope)
    return .resumed
  }

  func finishReturn(_ scope: SyncScope) throws {
    let file = stoppedURL(scope)
    if try stoppedSharing(scope) != nil { try FileManager.default.removeItem(at: file) }
  }

  /// What the choice is about: the whole journal, or after a stop the entries the log lacks.
  func joinSummary(_ scope: SyncScope) throws -> JoinSummary {
    guard let stopped = try stoppedSharing(scope), stopped.inLog != nil else {
      return try joinSummary()
    }
    return try summary(stopped)
  }

  private func summary(_ stopped: StoppedSharing) throws -> JoinSummary {
    let history = try Self.replay(verifiedJournalBytes())
    let timeline = Timeline(events: history.events, now: now())
    let inLog = stopped.inLog ?? []
    let kept = stopped.removedRoots.union(try removedRoots(.add, inLog: inLog))
    var entries: [TimelineEntry] = []
    for (id, entry) in Timeline.index(history.events).histories where !kept.contains(id) {
      guard !inLog.isSuperset(of: entry.all.map(\.id)),
        let value = timeline.correctionTarget(id)?.value, !value.isRunning
      else { continue }
      entries.append(TimelineEntry(id: id, value: value))
    }
    var summary = JoinSummary(entries: entries)
    if stopped.signIn != nil { summary.missing = Set(entries.map(\.id)) }
    return summary
  }

  /// Entries whose removal stays on this phone. After a stop, a removal still reaches an entry
  /// the log has; one removed before this log was ever shared never leaves.
  func privateRoots(_ choice: JoinChoice, scope: SyncScope) throws -> Set<UUID> {
    let stopped = try stoppedSharing(scope)
    return try (stopped?.removedRoots ?? [])
      .union(removedRoots(choice, inLog: stopped?.inLog ?? []))
  }

  /// One stretch at a time: starting one ends any other on this phone.
  func startSharing(
    _ choice: JoinChoice, as joinID: UUID, scope: SyncScope
  ) throws -> Set<UUID> {
    try stopSharing { !$0.isAnswer(for: scope, as: joinID) }
    return try privateRoots(choice, scope: scope)
  }

  /// Archive holds only what the log lacks or has in another version. Its own entries came back
  /// from the server. Entries stay whole, so that an archive can be restored on its own.
  func trimArchive(_ archive: URL, scope: SyncScope, arrived: ArrivedUploads) throws {
    guard try stoppedSharing(scope) != nil, let bytes = try verifiedSidecar(archive) else { return }
    let history = try Self.replay(bytes)
    let inLog = same(arrived, as: history)
    let returned = Timeline.index(history.events).histories.values.map { $0.all.map(\.id) }
      .filter { inLog.isSuperset(of: $0) }.joined()
    let gone = Set(returned)
    let kept = history.lines.filter { line in
      !(line.events == nil ? inLog : gone).isSuperset(of: Self.ids(line))
    }
    try staged.replace(archive, with: Self.joined(kept))
  }

  /// What the log has and this history doesn't contradict.
  private func same(_ arrived: ArrivedUploads, as history: Replay) -> Set<UUID> {
    let lines = arrived.uploads.flatMap(\.entries)
    let merged = sort(lines, into: history, clock: HybridClock(last: .init(wall: 0, counter: 0)))
    return Set(merged.matching).subtracting(merged.conflicts)
  }

  static func ids(_ line: Line) -> [UUID] {
    if let events = line.events { return events.map(\.id) }
    return [String(data: line.bytes, encoding: .utf8).flatMap(remoteID)].compactMap(\.self)
  }

  static func joined(_ lines: [Line]) -> Data {
    lines.reduce(into: Data()) { $0 += $1.bytes + [0x0A] }
  }
}
