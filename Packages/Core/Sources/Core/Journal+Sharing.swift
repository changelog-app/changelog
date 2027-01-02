import Foundation

public enum JoinChoice: String, Codable, Sendable { case add, archive }

public struct JoinSummary: Codable, Equatable, Sendable {
  public let count: Int
  public let firstDay: Date?
  public let lastDay: Date?
  /// Exactly the entries the log lacks. Set only after signing in brought the log back.
  public internal(set) var missing: Set<UUID>?

  public init(entries: [TimelineEntry], calendar: Calendar = .current) {
    let dates = entries.map(\.value.date)
    count = entries.count
    firstDay = dates.min().map(calendar.startOfDay(for:))
    lastDay = dates.max().map(calendar.startOfDay(for:))
  }
}

public struct JoinHistoryChanged: Error {
  public let latest: JoinSummary
}

public struct JoinReceipt: Codable, Sendable {
  enum CodingKeys: String, CodingKey {
    case logID, choice, conflictCount, summary
    case accountID, enrollmentID, removedRoots, archiveID, startedAt
    case completed = "complete"
  }

  let logID: UUID
  public let choice: JoinChoice
  public let summary: JoinSummary?
  public internal(set) var completed: Bool
  public internal(set) var conflictCount: Int?
  let accountID: UUID?
  let enrollmentID: UUID?
  var removedRoots: Set<UUID>?
  /// Set when this enrollment already has an archive from an earlier choice.
  var archiveID: UUID?
  /// Entries saved after it without an author come from an older version.
  var startedAt: Date?

  /// The answer to one log. An account can keep its caregiver ID across logs.
  func isAnswer(for scope: SyncScope, as joinID: UUID) -> Bool {
    accountID == scope.accountID && logID == scope.logID && enrollmentID == joinID
  }
}

extension Journal {
  private var sharingDirectory: URL { url.deletingLastPathComponent() }
  private var sharingMarker: URL {
    sharingDirectory.appendingPathComponent("\(url.lastPathComponent).sharing-v2")
  }

  func requireSharing() throws {
    guard !isolatedPractice else { throw SyncSessionError.realDataBlocked }
  }

  /// The marker belongs to this file, not this installation or account. A restored v1 file
  /// still needs conversion even if its directory already holds a marker.
  @discardableResult
  public func prepareSharing() throws -> UUID {
    try requireSharing()
    return try verifiedSharingIdentity()
  }

  public func sharingCaregiverID() throws -> UUID? {
    try requireSharing()
    guard try existingSharingDirectory(), let marker = try verifiedSidecar(sharingMarker) else {
      return nil
    }
    return try JSONDecoder().decode(UUID.self, from: marker)
  }

  #if DEBUG
    public func interruptSharingUpgrade(legacy: Data) throws -> UUID {
      try requireSharing()
      guard try Self.replay(legacy).lines.contains(where: \.legacy) else {
        throw JournalError.invalidLocation
      }
      try prepareFile()
      if try verifiedJournalBytes().isEmpty { try staged.replace(url, with: legacy) }
      return try verifiedSharingIdentity(
        upgradeWrite: StagedWrite { stage in
          if stage == .readBack { throw JournalError.verificationFailed }
        })
    }
  #endif

  func verifiedSharingIdentity(upgradeWrite: StagedWrite? = nil) throws -> UUID {
    try prepareFile()
    let previous = try verifiedSidecar(sharingMarker)
    try upgradeToV2(using: upgradeWrite ?? staged)
    let bytes = try verifiedJournalBytes()
    guard !(try Self.replay(bytes)).lines.contains(where: \.legacy) else {
      throw JournalError.verificationFailed
    }
    if let previous { return try JSONDecoder().decode(UUID.self, from: previous) }
    let id = UUID()
    try staged.replace(sharingMarker, with: JSONEncoder().encode(id))
    return id
  }

  public func joinSummary() throws -> JoinSummary {
    try requireSharing()
    // Neither answer moves a running timer: it's logged once it's stopped.
    return try JoinSummary(
      entries: Timeline(events: load(), now: now()).entries.filter { !$0.value.isRunning })
  }

  /// For syncing. Refuses the answer to another log.
  public func joinReceipt(logID: UUID, joinID: UUID, scope: SyncScope) throws -> JoinReceipt? {
    guard scope.logID == logID else { throw SyncSessionError.realDataBlocked }
    return try joinAnswer(joinID: joinID, scope: scope)
  }

  /// For joining. An account keeps its caregiver ID across logs, so each log has its own file.
  public func joinAnswer(joinID: UUID, scope: SyncScope) throws -> JoinReceipt? {
    try requireSharing()
    guard try existingSharingDirectory(),
      let bytes = try verifiedSidecar(receiptURL(scope, joinID))
    else { return nil }
    let receipt = try JSONDecoder().decode(JoinReceipt.self, from: bytes)
    guard receipt.isAnswer(for: scope, as: joinID), receipt.removedRoots != nil
    else { throw JournalError.restoreConflict }
    return receipt
  }

  /// Add can change the count during merge. Archive starts only once the file has moved.
  @discardableResult
  public func checkJoinHistory(
    logID: UUID, joinID: UUID, summary: JoinSummary?, scope: SyncScope
  ) throws -> JoinReceipt? {
    guard scope.logID == logID else { throw SyncSessionError.realDataBlocked }
    let receipt = try joinAnswer(joinID: joinID, scope: scope)
    if let receipt {
      let comparesAgain = receipt.summary?.missing != nil
      if receipt.completed || (receipt.choice == .add && receipt.summary != nil && !comparesAgain) {
        return receipt
      }
      let archived = try verifiedSidecar(archiveURL(receipt.archiveID ?? joinID)) != nil
      if receipt.choice == .archive, archived { return receipt }
    }
    let latest = try joinSummary(scope)
    let confirmed = receipt == nil ? summary : receipt?.summary
    guard confirmed == latest else {
      if receipt != nil { try FileManager.default.removeItem(at: receiptURL(scope, joinID)) }
      throw JoinHistoryChanged(latest: latest)
    }
    return receipt
  }

  /// - Parameters:
  ///   - arrived: Everything in the log.
  ///   - sendsDetails: This phone started the log, or the person tapped Add. Its birth date and sex
  ///     then go along, unless the log has either or a part of it couldn't be read.
  ///
  /// Call only after server approval and explicit choice. Never sends a line.
  /// The archive file is the durable cutoff: a retry can neither archive a second time nor
  /// mistake newly saved entries for pre-join history.
  @discardableResult
  // swiftlint:disable:next function_parameter_count
  public func finishJoin(
    logID: UUID, joinID: UUID, choice: JoinChoice, summary: JoinSummary?,
    arrived: ArrivedUploads, sendsDetails: Bool = false, scope: SyncScope
  ) throws -> Int? {
    guard scope.logID == logID else { throw SyncSessionError.realDataBlocked }
    guard !arrived.needsUpdate else { throw SyncFailure.needsUpdate }
    try prepareSharing()
    let receiptURL = receiptURL(scope, joinID)
    var receipt: JoinReceipt
    let prior = try checkJoinHistory(
      logID: logID, joinID: joinID, summary: summary, scope: scope)
    if let previous = prior {
      guard previous.choice == choice else { throw JournalError.restoreConflict }
      receipt = previous
      if !previous.completed {
        receipt.removedRoots?.formUnion(try privateRoots(choice, scope: scope))
        try record(receipt, at: receiptURL)
      }
    } else {
      receipt = JoinReceipt(
        logID: logID, choice: choice, summary: summary, completed: false, conflictCount: nil,
        accountID: scope.accountID, enrollmentID: joinID,
        removedRoots: try startSharing(choice, as: joinID, scope: scope),
        archiveID: try verifiedSidecar(archiveURL(joinID)) == nil ? nil : UUID())
      try record(receipt, at: receiptURL)
    }
    if !receipt.completed, choice == .archive {
      try archiveOnce(receipt.archiveID ?? joinID)
    }
    // A restored journal can lack entries from before its position.
    try clearCheckpoint(scope)
    let conflicts = try mergeScoped(arrived, scope: scope, author: joinID)
    if receipt.completed { return receipt.conflictCount }
    if choice == .archive {
      try trimArchive(archiveURL(receipt.archiveID ?? joinID), scope: scope, arrived: arrived)
    }
    try joinBirthDetails(
      sendsOwn: sendsDetails && choice == .add && arrived.isWhole, joinID: joinID, scope: scope)
    try markStretch()
    receipt.completed = true
    receipt.startedAt = now()
    receipt.conflictCount = choice == .add ? conflicts : nil
    try record(receipt, at: receiptURL)
    try finishReturn(scope)
    return receipt.conflictCount
  }

  func record(_ receipt: JoinReceipt, joinID: UUID, scope: SyncScope) throws {
    try record(receipt, at: receiptURL(scope, joinID))
  }

  private func record(_ receipt: JoinReceipt, at receiptURL: URL) throws {
    try staged.replace(receiptURL, with: JSONEncoder().encode(receipt))
  }

  func joinReceipts() throws -> [(file: URL, receipt: JoinReceipt)] {
    guard try existingSharingDirectory() else { return [] }
    let names = try FileManager.default.contentsOfDirectory(atPath: sharingDirectory.path)
    return try names.filter { $0.hasPrefix("log-") && $0.hasSuffix(".json") }.compactMap { name in
      let file = sharingDirectory.appendingPathComponent(name)
      return try verifiedSidecar(file).map {
        (file, try JSONDecoder().decode(JoinReceipt.self, from: $0))
      }
    }
  }

  /// Versions before encrypted logs only know "join-" files, so they see no shared log.
  private func receiptURL(_ scope: SyncScope, _ joinID: UUID) -> URL {
    sharingDirectory.appendingPathComponent(
      "log-\(scope.logID.uuidString)-\(joinID.uuidString).json")
  }

  /// Moves every finished entry whole. A running timer stays, with everything it depends on.
  /// A retry moves what the first run chose, edits made since included. Newer entries stay.
  private func archiveOnce(_ id: UUID) throws {
    let archive = archiveURL(id)
    let history = try Self.replay(verifiedJournalBytes())
    let started = try verifiedSidecar(archive).map(Self.replay)?.lines
    let chosen = started.map { Set($0.flatMap(Self.ids)) }
    let running = Timeline(events: history.events, now: now()).openSessions.map(\.id)
    var moving = Set<UUID>()
    var staying = Set<UUID>()
    for (root, entry) in Timeline.index(history.events).histories {
      let ids = entry.all.map(\.id)
      if running.contains(root) || chosen?.isDisjoint(with: ids) == true {
        staying.formUnion(ids)
      } else {
        moving.formUnion(ids)
      }
    }
    let gone = Set(
      history.lines.flatMap(Self.ids).filter { id in
        moving.contains(id) || (!staying.contains(id) && chosen?.contains(id) != false)
      })
    let onDisk = Set(history.lines.map(\.bytes))
    let kept = (started ?? []).filter {
      staying.isDisjoint(with: Self.ids($0)) || !onDisk.contains($0.bytes)
    }
    let added = history.lines.filter { line in
      let ids = Self.ids(line)
      return !gone.isDisjoint(with: ids) && chosen?.isDisjoint(with: ids) != false
    }
    try staged.replace(archive, with: Self.joined(kept + added))
    try staged.replace(
      url, with: Self.joined(history.lines.filter { gone.isDisjoint(with: Self.ids($0)) }))
  }

  /// Local archive handles, not shared-log IDs. Rejoining a log can create a second archive.
  public func archivedLogIDs() throws -> [UUID] {
    try requireSharing()
    guard try existingSharingDirectory() else { return [] }
    let names = try FileManager.default.contentsOfDirectory(atPath: sharingDirectory.path)
    return try names.sorted().compactMap { name in
      guard name.hasPrefix("archive-"), name.hasSuffix(".jsonl"),
        let id = UUID(uuidString: String(name.dropFirst("archive-".count).dropLast(".jsonl".count)))
      else { return nil }
      let attributes = try FileManager.default.attributesOfItem(atPath: archiveURL(id).path)
      return (attributes[.size] as? NSNumber)?.intValue == 0 ? nil : id
    }
  }

  public func archivedEvents(logID: UUID) throws -> [CareEvent] {
    let history = try archivedHistory(logID: logID)
    guard history.skipped == 0 else { throw JournalError.unsupportedHistory }
    return history.events
  }

  func archivedHistory(logID: UUID) throws -> Replay {
    try requireSharing()
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(archiveURL(logID)) else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    return try Self.replay(bytes)
  }

  private func archiveURL(_ id: UUID) -> URL {
    sharingDirectory.appendingPathComponent("archive-\(id.uuidString).jsonl")
  }

  func existingSharingDirectory() throws -> Bool {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: sharingDirectory.path)
      guard attributes[.type] as? FileAttributeType == .typeDirectory else {
        throw JournalError.invalidLocation
      }
      return true
    } catch CocoaError.fileReadNoSuchFile {
      return false
    }
  }

  func verifiedJournalBytes() throws -> Data {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.synchronize()
    let bytes = try Data(contentsOf: url)
    guard try readBack(url, 0) == bytes else { throw JournalError.verificationFailed }
    return bytes
  }

  func verifiedSidecar(_ file: URL) throws -> Data? {
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    guard attributes[.type] as? FileAttributeType == .typeRegular,
      (attributes[.referenceCount] as? NSNumber)?.intValue == 1
    else { throw JournalError.invalidLocation }
    try Self.verifyProtection(at: file)
    return try Data(contentsOf: file)
  }
}
