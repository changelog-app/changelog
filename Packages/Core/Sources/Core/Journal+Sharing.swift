import Foundation

public enum SharingJournal {
  private static let practiceJournals = PracticeJournals()

  /// Membership never uses the transport demo's journal: that session automatically uploads.
  public static func select(directory: URL, realJournal: Journal) throws -> Journal {
    guard directory.isFileURL else { throw JournalError.invalidLocation }
    if SyncPolicy.realDataEnabled { return realJournal }
    let url = directory.resolvingSymlinksInPath().standardizedFileURL
      .appendingPathComponent("MembershipPracticeJournal/events.jsonl")
    guard url.resolvingSymlinksInPath() != realJournal.url.resolvingSymlinksInPath() else {
      throw JournalError.invalidLocation
    }
    return practiceJournals.journal(at: url)
  }
}

// Scenes, backup sheets and the join flow must serialize reads and staged writes on one actor.
private final class PracticeJournals: @unchecked Sendable {
  private struct Slot { weak var journal: Journal? }
  private let lock = NSLock()
  private var slots: [URL: Slot] = [:]

  func journal(at url: URL) -> Journal {
    lock.withLock {
      if let existing = slots[url]?.journal { return existing }
      slots = slots.filter { $0.value.journal != nil }
      let journal = Journal(practiceURL: url, readBack: nil)
      slots[url] = Slot(journal: journal)
      return journal
    }
  }
}

public enum JoinChoice: String, Codable, Sendable { case add, archive }

public struct JoinSummary: Codable, Equatable, Sendable {
  public let count: Int
  public let firstDay: Date?
  public let lastDay: Date?
  /// Part of it was logged by someone else in an earlier shared log.
  public let includesOthers: Bool

  public init(
    entries: [TimelineEntry], includesOthers: Bool = false, calendar: Calendar = .current
  ) {
    self.includesOthers = includesOthers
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
    case accountID, enrollmentID, removedRoots, archiveID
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
}

extension Journal {
  private var sharingDirectory: URL { url.deletingLastPathComponent() }
  private var sharingMarker: URL {
    sharingDirectory.appendingPathComponent("\(url.lastPathComponent).sharing-v2")
  }

  func requireSharing() throws {
    guard isolatedPractice || SyncPolicy.realDataEnabled else {
      throw SyncSessionError.realDataBlocked
    }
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
    if previous == nil, isolatedPractice {
      try seedPracticeIfEmpty(SyncSession.practiceSeedLines())
    }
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
    let events = try load()
    let timeline = Timeline(events: events, now: now())
    let own = try ownEnrollments()
    let histories = Timeline.index(events).histories
    // Neither answer moves a running timer: it's logged once it's stopped.
    let entries = timeline.entries.filter { !$0.value.isRunning }
    let others = entries.contains { entry in
      histories[entry.id]?.all.contains { $0.by.map { !own.contains($0) } ?? false } ?? false
    }
    return JoinSummary(entries: entries, includesOthers: others)
  }

  public func joinReceipt(
    logID: UUID, joinID: UUID, scope: SyncScope? = nil
  ) throws -> JoinReceipt? {
    try requireSharing()
    guard (scope?.practice ?? true) == isolatedPractice, scope?.logID ?? logID == logID else {
      throw SyncSessionError.realDataBlocked
    }
    guard try existingSharingDirectory(),
      let bytes = try verifiedSidecar(receiptURL(joinID))
    else { return nil }
    let receipt = try JSONDecoder().decode(JoinReceipt.self, from: bytes)
    guard receipt.logID == logID,
      receipt.accountID == (isolatedPractice ? nil : scope?.accountID),
      receipt.enrollmentID == (isolatedPractice ? nil : joinID),
      (receipt.removedRoots == nil) == isolatedPractice
    else { throw JournalError.restoreConflict }
    return receipt
  }

  /// Add can change the count during merge. Archive starts only once the file has moved.
  @discardableResult
  public func checkJoinHistory(
    logID: UUID, joinID: UUID, summary: JoinSummary?, scope: SyncScope? = nil
  ) throws -> JoinReceipt? {
    let receipt = try joinReceipt(logID: logID, joinID: joinID, scope: scope)
    if let receipt {
      if receipt.completed || (receipt.choice == .add && receipt.summary != nil) { return receipt }
      let archived = try verifiedSidecar(archiveURL(receipt.archiveID ?? joinID)) != nil
      if receipt.choice == .archive, archived { return receipt }
    }
    let latest = try joinSummary(scope)
    let confirmed = receipt == nil ? summary : receipt?.summary
    guard confirmed == latest else {
      if receipt != nil { try FileManager.default.removeItem(at: receiptURL(joinID)) }
      throw JoinHistoryChanged(latest: latest)
    }
    return receipt
  }

  /// Call only after server approval and explicit choice. Never sends a line.
  /// The archive file is the durable cutoff: a retry can neither archive a second time nor
  /// mistake newly saved entries for pre-join history.
  @discardableResult
  public func finishJoin(
    logID: UUID, joinID: UUID, choice: JoinChoice, summary: JoinSummary?, lines: [String],
    scope: SyncScope? = nil
  ) throws -> Int? {
    guard (scope?.practice ?? true) == isolatedPractice, scope?.logID ?? logID == logID else {
      throw SyncSessionError.realDataBlocked
    }
    try prepareSharing()
    guard lines.allSatisfy({ Self.remoteID($0) != nil }) else { throw JournalError.corrupted }
    let receiptURL = receiptURL(joinID)
    var receipt: JoinReceipt
    let prior = try checkJoinHistory(
      logID: logID, joinID: joinID, summary: summary, scope: scope)
    if let previous = prior {
      guard previous.choice == choice else { throw JournalError.restoreConflict }
      receipt = previous
      if !previous.completed, !isolatedPractice {
        receipt.removedRoots?.formUnion(try privateRoots(choice, scope: scope))
        try record(receipt, at: receiptURL)
      }
    } else {
      receipt = JoinReceipt(
        logID: logID, choice: choice, summary: summary, completed: false, conflictCount: nil,
        accountID: isolatedPractice ? nil : scope?.accountID,
        enrollmentID: isolatedPractice ? nil : joinID,
        removedRoots: isolatedPractice ? nil : try startSharing(choice, as: joinID, scope: scope),
        archiveID: try verifiedSidecar(archiveURL(joinID)) == nil ? nil : UUID())
      try record(receipt, at: receiptURL)
    }
    if !receipt.completed {
      if choice == .archive { try archiveOnce(receipt.archiveID ?? joinID) }
      if let scope { try clearCheckpoint(scope) }
      if isolatedPractice {
        try staged.replace(
          sharingDirectory.appendingPathComponent("confirmed-ids.json"), with: Data("[]".utf8))
      }
    }
    let conflicts =
      try scope.map { try mergeScoped(lines, scope: $0, author: joinID) }
      ?? mergeConfirmed(lines).conflictCount
    if receipt.completed { return receipt.conflictCount }
    if !isolatedPractice, let scope {
      if choice == .archive {
        try trimArchive(archiveURL(receipt.archiveID ?? joinID), scope: scope, lines: lines)
      }
      try rememberEnrollment(joinID)
    }
    receipt.completed = true
    receipt.conflictCount = choice == .add ? conflicts : nil
    try record(receipt, at: receiptURL)
    if !isolatedPractice, let scope { try finishReturn(scope) }
    return receipt.conflictCount
  }

  func record(_ receipt: JoinReceipt, joinID: UUID) throws {
    try record(receipt, at: receiptURL(joinID))
  }

  private func record(_ receipt: JoinReceipt, at receiptURL: URL) throws {
    try staged.replace(receiptURL, with: JSONEncoder().encode(receipt))
  }

  func joinReceipts() throws -> [(file: URL, receipt: JoinReceipt)] {
    guard try existingSharingDirectory() else { return [] }
    let names = try FileManager.default.contentsOfDirectory(atPath: sharingDirectory.path)
    return try names.filter { $0.hasPrefix("join-") && $0.hasSuffix(".json") }.compactMap { name in
      let file = sharingDirectory.appendingPathComponent(name)
      return try verifiedSidecar(file).map {
        (file, try JSONDecoder().decode(JoinReceipt.self, from: $0))
      }
    }
  }

  /// This caregiver's IDs in every log this journal joined, to tell own entries from others'.
  private var enrollmentsURL: URL {
    sharingDirectory.appendingPathComponent("own-enrollments.json")
  }

  func ownEnrollments() throws -> Set<UUID> {
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(enrollmentsURL) else {
      return []
    }
    return try JSONDecoder().decode(Set<UUID>.self, from: bytes)
  }

  func rememberEnrollment(_ joinID: UUID) throws {
    let own = try ownEnrollments()
    guard !own.contains(joinID) else { return }
    try staged.replace(enrollmentsURL, with: JSONEncoder().encode(own.union([joinID])))
  }

  private func receiptURL(_ joinID: UUID) -> URL {
    sharingDirectory.appendingPathComponent("join-\(joinID.uuidString).json")
  }

  /// The archive's own lines tell a retry what is left to move, even after new entries.
  /// A running timer stays, with everything it depends on.
  private func archiveOnce(_ id: UUID) throws {
    let archive = archiveURL(id)
    let history = try Self.replay(verifiedJournalBytes())
    if try verifiedSidecar(archive) == nil {
      let histories = Timeline.index(history.events).histories
      let open = Timeline(events: history.events, now: now()).openSessions
      let running = Set(open.compactMap { histories[$0.id]?.all.map(\.id) }.joined())
      let finished = history.lines.filter { line in
        line.events?.contains { running.contains($0.id) } != true
      }
      try staged.replace(archive, with: Self.joined(finished))
    }
    let moved = try Set(Self.replay(verifiedSidecar(archive) ?? Data()).lines.map(\.bytes))
    try staged.replace(url, with: Self.joined(history.lines.filter { !moved.contains($0.bytes) }))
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
    try requireSharing()
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(archiveURL(logID)) else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    let history = try Self.replay(bytes)
    guard history.skipped == 0 else { throw JournalError.unsupportedHistory }
    return Timeline.targetsFirst(history.events)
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
