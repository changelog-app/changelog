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
}

public enum SharingReturn: Equatable, Sendable {
  /// This phone never shared this log.
  case first
  /// Nothing new here: sharing resumed.
  case resumed
  /// Something is new. Ask again after comparing with the log's lines.
  case compare
  case choose(JoinSummary)
}

extension Journal {
  private func stoppedURL(_ scope: SyncScope) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(
      "stopped-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
  }

  private func stoppedSharing(_ scope: SyncScope) throws -> StoppedSharing? {
    guard !scope.practice, try existingSharingDirectory(),
      let bytes = try verifiedSidecar(stoppedURL(scope))
    else { return nil }
    return try JSONDecoder().decode(StoppedSharing.self, from: bytes)
  }

  /// An answer covers one unbroken stretch: this account, this log, until sharing stops here.
  /// Sign-out, Leave, End and removal end it. A relaunch or an outage doesn't.
  /// - Parameter account: Someone still signed in keeps their own stretch.
  public func stopSharing(except account: UUID? = nil) throws {
    guard !isolatedPractice else { return }
    try stopSharing { $0.accountID != account }
  }

  func stopSharing(where stops: (JoinReceipt) -> Bool) throws {
    let receipts = try joinReceipts().filter { stops($0.receipt) }
    guard !receipts.isEmpty else { return }
    // An unreadable journal counts as all new: that asks again instead of uploading unasked.
    let events = (try? Set(Self.replay(verifiedJournalBytes()).events.map(\.id))) ?? []
    for (file, receipt) in receipts {
      // An interrupted answer never started sharing. Drop it, so that it's asked again.
      if receipt.completed, let account = receipt.accountID {
        let stopped = StoppedSharing(
          choice: receipt.choice, conflictCount: receipt.conflictCount,
          removedRoots: receipt.removedRoots ?? [], events: events)
        let scope = SyncScope(accountID: account, logID: receipt.logID, practice: false)
        try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
      }
      try FileManager.default.removeItem(at: file)
      guard try verifiedSidecar(file) == nil else { throw JournalError.verificationFailed }
    }
  }

  /// Coming back to a log this phone shared before, under the same or a new enrollment.
  /// - Parameter lines: Everything in the log. Needed only after `.compare`.
  public func returnToLog(
    joinID: UUID, scope: SyncScope, lines: [String]? = nil
  ) throws -> SharingReturn {
    try requireScope(scope)
    try stopSharing { $0.enrollmentID != joinID }
    guard var stopped = try stoppedSharing(scope) else { return .first }
    let history = try Self.replay(verifiedJournalBytes())
    if !stopped.events.isSuperset(of: history.events.map(\.id)) {
      guard let lines else { return .compare }
      stopped.inLog = same(lines, as: history)
      try staged.replace(stoppedURL(scope), with: JSONEncoder().encode(stopped))
      let missing = try summary(stopped)
      if missing.count > 0 { return .choose(missing) }
    }
    // The journal may have been archived meanwhile. Read the log from the start.
    try clearCheckpoint(scope)
    try record(
      JoinReceipt(
        logID: scope.logID, choice: stopped.choice, summary: nil, completed: true,
        conflictCount: stopped.conflictCount, accountID: scope.accountID, enrollmentID: joinID,
        removedRoots: lines == nil ? stopped.removedRoots : try privateRoots(.add, scope: scope)),
      joinID: joinID)
    try finishReturn(scope)
    return .resumed
  }

  func finishReturn(_ scope: SyncScope) throws {
    let file = stoppedURL(scope)
    if try stoppedSharing(scope) != nil { try FileManager.default.removeItem(at: file) }
  }

  /// What the choice is about: the whole journal, or after a stop the entries the log lacks.
  func joinSummary(_ scope: SyncScope?) throws -> JoinSummary {
    guard let scope, let stopped = try stoppedSharing(scope), stopped.inLog != nil else {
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
    return JoinSummary(entries: entries)
  }

  /// Entries whose removal stays on this phone. After a stop, a removal still reaches an entry
  /// the log has; one removed before this log was ever shared never leaves.
  func privateRoots(_ choice: JoinChoice, scope: SyncScope?) throws -> Set<UUID> {
    let stopped = try scope.flatMap(stoppedSharing)
    return try (stopped?.removedRoots ?? [])
      .union(removedRoots(choice, inLog: stopped?.inLog ?? []))
  }

  /// One stretch at a time: starting one ends any other on this phone.
  func startSharing(
    _ choice: JoinChoice, as joinID: UUID, scope: SyncScope?
  ) throws -> Set<UUID> {
    try stopSharing { $0.enrollmentID != joinID }
    return try privateRoots(choice, scope: scope)
  }

  /// Archive holds only what the log lacks or has in another version. Its own entries came back
  /// from the server. Entries stay whole, so that an archive can be restored on its own.
  func trimArchive(_ archive: URL, scope: SyncScope, lines: [String]) throws {
    guard try stoppedSharing(scope) != nil, let bytes = try verifiedSidecar(archive) else { return }
    let history = try Self.replay(bytes)
    let inLog = same(lines, as: history)
    let returned = Timeline.index(history.events).histories.values.map { $0.all.map(\.id) }
      .filter { inLog.isSuperset(of: $0) }.joined()
    let gone = Set(returned)
    let kept = history.lines.filter { line in
      !(line.events == nil ? inLog : gone).isSuperset(of: Self.ids(line))
    }
    try staged.replace(archive, with: Self.joined(kept))
  }

  /// What the log has and this history doesn't contradict.
  private func same(_ lines: [String], as history: Replay) -> Set<UUID> {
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
