import Foundation

/// Private on-disk mode authority. Use one instance per application support directory.
public actor DemoModeStore {
  public enum Phase: String, Codable, Sendable { case entering, active, ending }
  public enum ReturnLocation: String, Codable, Sendable { case today, timeline, growth, caregivers }

  public struct Session: Equatable, Sendable {
    public let id: UUID
    public let phase: Phase
    public let wasSignedIn: Bool?
    public let returnLocation: ReturnLocation
  }

  public enum Failure: Error, Equatable {
    case transitionInProgress, staleSession, unreadableRecord, workspaceNotErased, demoUnavailable
  }

  public struct Access: Equatable, Sendable {
    public let demoID: UUID?
    let generation: UUID
  }

  private struct Record: Codable {
    let version: Int
    let id: UUID
    let phase: Phase
    let wasSignedIn: Bool?
    let returnLocation: ReturnLocation?
  }

  private let directory: URL
  private var recordURL: URL { directory.appendingPathComponent("state.json") }
  private var workspace: URL { directory.appendingPathComponent("Workspace", isDirectory: true) }
  private var journalURL: URL { workspace.appendingPathComponent("events.jsonl") }
  private let realJournal: Journal
  let appGroupSupport: URL?
  private var cachedDemo: Journal?
  private var realGeneration = UUID()
  private var journalUsers = 0

  public init(
    applicationSupport: URL, realJournal: Journal? = nil, appGroupSupport: URL? = nil
  ) {
    directory = applicationSupport.appendingPathComponent("DemoMode", isDirectory: true)
    self.appGroupSupport = appGroupSupport
    self.realJournal =
      realJournal
      ?? Journal(url: applicationSupport.appendingPathComponent("CareJournal/events.jsonl"))
  }

  /// Only a missing record and workspace mean real mode. Errors must not fall back to real data.
  public func current() throws -> Session? {
    guard directory.isFileURL else { throw JournalError.invalidLocation }
    guard let directoryType = try itemType(at: directory) else { return nil }
    guard directoryType == .typeDirectory else { throw Failure.unreadableRecord }
    guard let recordType = try itemType(at: recordURL) else {
      guard try itemType(at: workspace) == nil else { throw Failure.unreadableRecord }
      return nil
    }
    guard recordType == .typeRegular else { throw Failure.unreadableRecord }
    do {
      try Journal.verifyProtection(at: recordURL)
      let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: recordURL))
      guard record.version == 1, record.wasSignedIn != nil || record.phase == .ending else {
        throw Failure.unreadableRecord
      }
      return Session(
        id: record.id, phase: record.phase, wasSignedIn: record.wasSignedIn,
        returnLocation: record.returnLocation ?? .caregivers)
    } catch {
      throw Failure.unreadableRecord
    }
  }

  /// Persist entry before suspending the real session. Interrupted entry can roll back via cleanup.
  @discardableResult
  public func beginEntry(
    wasSignedIn: Bool, returnLocation: ReturnLocation = .caregivers
  ) throws -> Session {
    guard try current() == nil, journalUsers == 0 else { throw Failure.transitionInProgress }
    let demoPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
    let realPath = realJournal.url.resolvingSymlinksInPath().standardizedFileURL.path
    let realDirectory = realJournal.url.deletingLastPathComponent()
      .resolvingSymlinksInPath().standardizedFileURL.path
    guard realPath != demoPath, !realPath.hasPrefix(demoPath + "/"),
      realDirectory != demoPath, !realDirectory.hasPrefix(demoPath + "/")
    else { throw JournalError.invalidLocation }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    #if os(iOS)
      var protectedDirectory = directory
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try protectedDirectory.setResourceValues(values)
      protectedDirectory.removeAllCachedResourceValues()
      guard
        try protectedDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
          .isExcludedFromBackup == true
      else { throw JournalError.protectionUnavailable }
    #endif
    try StagedWrite.removeStrayTemps(in: directory)
    try publish(.unavailable)
    realGeneration = UUID()
    return try save(
      Session(
        id: UUID(), phase: .entering, wasSignedIn: wasSignedIn, returnLocation: returnLocation))
  }

  /// Recover only after an unreadable record is reported and the user confirms erasure.
  /// Unknown sign-in provenance is not permission to remove a preexisting login.
  public func beginRecovery() throws -> Session {
    do {
      _ = try current()
      throw Failure.staleSession
    } catch Failure.unreadableRecord {
      guard journalUsers == 0, try itemType(at: directory) == .typeDirectory else {
        throw Failure.transitionInProgress
      }
      let type = try itemType(at: recordURL)
      guard type == nil || type == .typeRegular else { throw Failure.unreadableRecord }
      try publish(.unavailable)
      realGeneration = UUID()
      return try save(
        Session(id: UUID(), phase: .ending, wasSignedIn: nil, returnLocation: .caregivers))
    }
  }

  /// Seed only this workspace, with generated data. The real journal is never passed in.
  public func seed(_ id: UUID, now: Date = .now) throws {
    _ = try require(id, phase: .entering)
    guard try itemType(at: workspace) == nil else { throw Failure.transitionInProgress }
    try FileManager.default.createDirectory(
      at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var lines = Data()
    for event in Self.samples(now: now, author: id) {
      lines.append(try Journal.line(for: event))
      lines.append(0x0A)
    }
    try StagedWrite().replace(journalURL, with: lines)
    try Journal.verifyProtection(at: journalURL)
  }

  /// Call after suspending the real session and projecting demo mode to extensions.
  public func activate(_ id: UUID) throws {
    let session = try require(id, phase: .entering)
    guard try itemType(at: workspace) == .typeDirectory else { throw JournalError.invalidLocation }
    try Journal.verifyProtection(at: journalURL)
    let bytes = try Data(contentsOf: journalURL)
    let history = try Journal.replay(bytes)
    guard history.offset == bytes.count, !history.events.isEmpty, history.skipped == 0,
      history.events.allSatisfy({ $0.by == id || $0.by == SyncSession.partnerID })
    else { throw JournalError.verificationFailed }
    _ = try transition(session, to: .active)
    try publish(.demo(sessionID: id))
  }

  /// Persist exit before draining in-flight work and clearing demo resources.
  public func beginExit(_ id: UUID) throws {
    let session = try require(id, phase: .active)
    try publish(.unavailable)
    _ = try transition(session, to: .ending)
  }

  /// Call after draining demo writers. Includes journal sidecars and any staged writes.
  public func eraseWorkspace(_ id: UUID) throws {
    _ = try requireCleanup(id)
    guard journalUsers == 0 else { throw Failure.transitionInProgress }
    cachedDemo = nil
    if try itemType(at: workspace) != nil {
      try FileManager.default.removeItem(at: workspace)
    }
    try verifyErased()
  }

  /// Call after all other demo resources are erased. Then reconcile the projection.
  public func finishCleanup(_ id: UUID) throws {
    _ = try requireCleanup(id)
    guard journalUsers == 0 else { throw Failure.transitionInProgress }
    try verifyErased()
    try StagedWrite.removeStrayTemps(in: directory)
    try FileManager.default.removeItem(at: recordURL)
    realGeneration = UUID()
  }
}

extension DemoModeStore {
  /// Carry this token with work started in the current mode, including any result of an await.
  public func access() throws -> Access {
    guard let session = try current() else {
      return Access(demoID: nil, generation: realGeneration)
    }
    guard session.phase == .active else { throw Failure.transitionInProgress }
    return Access(demoID: session.id, generation: session.id)
  }

  /// Validate and commit a synchronous effect in one turn. Recheck after asynchronous work.
  public func perform<Value: Sendable>(
    _ access: Access, _ effect: @Sendable () throws -> Value
  ) throws -> Value {
    try validate(access)
    return try effect()
  }

  /// The operation runs on the selected Journal actor. Do not retain that actor or detach work.
  public func withJournal<Value: Sendable>(
    _ access: Access, _ operation: @Sendable (isolated Journal) throws -> Value
  ) async throws -> Value {
    try validate(access)
    let journal = try selectedJournal(for: access)
    let result = try await journal.perform(in: self, access: access, operation)
    try validate(access)
    return result
  }

  private func selectedJournal(for access: Access) throws -> Journal {
    if access.demoID == nil { return realJournal }
    guard try itemType(at: workspace) == .typeDirectory,
      try itemType(at: journalURL) == .typeRegular
    else { throw Failure.demoUnavailable }
    let journal = cachedDemo ?? Journal(practiceURL: journalURL, readBack: nil)
    cachedDemo = journal
    return journal
  }

  fileprivate func reserve(_ access: Access) throws {
    try validate(access)
    journalUsers += 1
  }

  fileprivate func release() {
    journalUsers -= 1
  }

  private func validate(_ token: Access) throws {
    try Task.checkCancellation()
    let session = try current()
    if let session {
      guard session.phase == .active, token.demoID == session.id else {
        throw Failure.staleSession
      }
    } else {
      guard token.demoID == nil, token.generation == realGeneration else {
        throw Failure.staleSession
      }
    }
  }

  private func require(_ id: UUID, phase: Phase) throws -> Session {
    guard let session = try current(), session.id == id, session.phase == phase else {
      throw Failure.staleSession
    }

    return session
  }

  private func requireCleanup(_ id: UUID) throws -> Session {
    guard let session = try current(), session.id == id, session.phase != .active else {
      throw Failure.staleSession
    }
    return session
  }

  private func verifyErased() throws {
    guard try itemType(at: workspace) == nil else { throw Failure.workspaceNotErased }
  }

  private func transition(_ session: Session, to phase: Phase) throws -> Session {
    try save(
      Session(
        id: session.id, phase: phase, wasSignedIn: session.wasSignedIn,
        returnLocation: session.returnLocation))
  }

  private func save(_ session: Session) throws -> Session {
    let record = Record(
      version: 1, id: session.id, phase: session.phase, wasSignedIn: session.wasSignedIn,
      returnLocation: session.returnLocation)
    try StagedWrite().replace(recordURL, with: JSONEncoder().encode(record))
    try Journal.verifyProtection(at: recordURL)
    return session
  }

  private func itemType(at url: URL) throws -> FileAttributeType? {
    do {
      guard
        let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type]
          as? FileAttributeType
      else { throw JournalError.invalidLocation }
      return type
    } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private static func samples(now: Date, author: UUID) -> [CareEvent] {
    let formula: CareEvent.Kind = .bottle(
      amount: Volume(value: 120, unit: .milliliters), milk: .formula)
    let growth = GrowthMeasurement(weight: Weight(value: 5.2, unit: .kilograms))
    let entries: [(TimeInterval, CareEvent.Kind)] = [
      (8_640_000, .growth(GrowthMeasurement(weight: Weight(value: 3.4, unit: .kilograms)))),
      (86_400, .growth(growth)),
      (52_000, formula),
      (41_600, formula),
      (31_200, formula),
      (2_700, .diaper(.wet)),
    ]
    return entries.map { age, kind in
      let caregiver = kind == formula ? SyncSession.partnerID : author
      return CareEvent(date: now.addingTimeInterval(-age), kind: kind, by: caregiver)
    }
  }
}

extension Journal {
  fileprivate func perform<Value: Sendable>(
    in mode: DemoModeStore, access: DemoModeStore.Access,
    _ operation: @Sendable (isolated Journal) throws -> Value
  ) async throws -> Value {
    try await mode.reserve(access)
    let result = Result {
      try Task.checkCancellation()
      return try operation(self)
    }
    await mode.release()
    return try result.get()
  }
}
