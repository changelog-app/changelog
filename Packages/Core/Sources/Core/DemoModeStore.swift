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
  private var recoveryURL: URL {
    directory.deletingLastPathComponent().appendingPathComponent("DemoMode.recovery.json")
  }
  private var workspace: URL { directory.appendingPathComponent("Workspace", isDirectory: true) }
  private var journalURL: URL { workspace.appendingPathComponent("events.jsonl") }
  private let realJournal: Journal
  let appGroupSupport: URL?
  private var cachedDemo: Journal?
  private var realGeneration = UUID()
  private var journalUsers = 0
  private var drainWaiters: [CheckedContinuation<Void, Never>] = []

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
    if let recoveryType = try demoItemType(at: recoveryURL) {
      guard recoveryType == .typeRegular else { throw Failure.unreadableRecord }
      let recovery = try readRecord(at: recoveryURL)
      guard recovery.phase == .ending, recovery.wasSignedIn == nil else {
        throw Failure.unreadableRecord
      }
      return recovery
    }
    guard let directoryType = try demoItemType(at: directory) else { return nil }
    guard directoryType == .typeDirectory else { throw Failure.unreadableRecord }
    guard let recordType = try demoItemType(at: recordURL) else {
      guard try demoItemType(at: workspace) == nil else { throw Failure.unreadableRecord }
      return nil
    }
    guard recordType == .typeRegular else { throw Failure.unreadableRecord }
    return try readRecord(at: recordURL)
  }

  private func readRecord(at url: URL) throws -> Session {
    do {
      try Journal.verifyProtection(at: url)
      let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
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
  ) async throws -> Session {
    try Task.checkCancellation()
    guard try current() == nil else { throw Failure.transitionInProgress }
    try verifyRealOutsideDemo()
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
    let session = try save(
      Session(
        id: UUID(), phase: .entering, wasSignedIn: wasSignedIn, returnLocation: returnLocation))
    realGeneration = UUID()
    try publish(.demo(sessionID: session.id))
    try await waitForDrain(session.id)
    return session
  }

  /// Recover only after an unreadable record is reported and the user confirms erasure.
  /// Unknown sign-in provenance is not permission to remove a preexisting login.
  public func beginRecovery() throws -> Session {
    do {
      _ = try current()
      throw Failure.staleSession
    } catch Failure.unreadableRecord {
      try verifyRealOutsideDemo()
      let session = Session(
        id: UUID(), phase: .ending, wasSignedIn: nil, returnLocation: .caregivers)
      let directoryType = try demoItemType(at: directory)
      let recordType = directoryType == .typeDirectory ? try demoItemType(at: recordURL) : nil
      let recoveryType = try demoItemType(at: recoveryURL)
      guard recoveryType == nil || recoveryType == .typeRegular else {
        throw Failure.unreadableRecord
      }
      let replaceRecord =
        recoveryType == nil && directoryType == .typeDirectory
        && (recordType == nil || recordType == .typeRegular)
      // A sibling record keeps recovery durable while an unsafe path is removed.
      _ = try save(session, at: replaceRecord ? recordURL : recoveryURL)
      realGeneration = UUID()
      try publish(.demo(sessionID: session.id))
      return session
    }
  }

  /// Wait for reserved journal turns without admitting new ones during a transition.
  public func waitForDrain(_ id: UUID) async throws {
    _ = try requireCleanup(id)
    if journalUsers != 0 {
      await withCheckedContinuation { drainWaiters.append($0) }
    }
    _ = try requireCleanup(id)
    try Task.checkCancellation()
  }

  /// Seed only this workspace, with generated data. The real journal is never passed in.
  public func seed(_ id: UUID, now: Date = .now) throws {
    _ = try require(id, phase: .entering)
    guard journalUsers == 0, try demoItemType(at: workspace) == nil else {
      throw Failure.transitionInProgress
    }
    try FileManager.default.createDirectory(
      at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var lines = Data()
    for event in demoSamples(now: now, author: id) {
      lines.append(try Journal.line(for: event))
      lines.append(0x0A)
    }
    try StagedWrite().replace(journalURL, with: lines)
    try Journal.verifyProtection(at: journalURL)
  }

  /// Verify the seed and project demo mode before committing activation.
  public func activate(_ id: UUID) throws {
    let session = try require(id, phase: .entering)
    guard journalUsers == 0 else { throw Failure.transitionInProgress }
    guard try demoItemType(at: workspace) == .typeDirectory,
      try demoItemType(at: journalURL) == .typeRegular
    else { throw JournalError.invalidLocation }
    try Journal.verifyProtection(at: journalURL)
    let bytes = try Data(contentsOf: journalURL)
    let history = try Journal.replay(bytes)
    guard history.offset == bytes.count, !history.events.isEmpty, history.skipped == 0,
      history.events.allSatisfy({ $0.by == id || $0.by == SyncSession.partnerID })
    else { throw JournalError.verificationFailed }
    try publish(.demo(sessionID: id))
    _ = try transition(session, to: .active)
  }

  /// Persist exit before draining in-flight work and clearing demo resources.
  public func beginExit(_ id: UUID) throws {
    let session = try require(id, phase: .active)
    _ = try transition(session, to: .ending)
  }

  /// Call after draining demo writers. Includes journal sidecars and any staged writes.
  public func eraseWorkspace(_ id: UUID) throws {
    _ = try requireCleanup(id)
    guard journalUsers == 0 else { throw Failure.transitionInProgress }
    cachedDemo = nil
    if let type = try demoItemType(at: directory) {
      if type == .typeDirectory {
        try removeIfPresent(workspace)
      } else {
        try removeIfPresent(directory)
      }
    }
    try verifyErased()
  }

  /// Call after all other demo resources are erased. Then reconcile the projection.
  public func finishCleanup(_ id: UUID) throws {
    _ = try requireCleanup(id)
    guard journalUsers == 0 else { throw Failure.transitionInProgress }
    try verifyErased()
    if try demoItemType(at: directory) == .typeDirectory {
      try StagedWrite.removeStrayTemps(in: directory)
      try removeIfPresent(recordURL)
    }
    try removeIfPresent(recoveryURL)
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
    guard try demoItemType(at: workspace) == .typeDirectory,
      try demoItemType(at: journalURL) == .typeRegular
    else { throw Failure.demoUnavailable }
    let journal =
      cachedDemo
      ?? Journal(practiceURL: journalURL, readBack: nil, backupEligible: false)
    cachedDemo = journal
    return journal
  }

  fileprivate func reserve(_ access: Access) throws {
    try validate(access)
    journalUsers += 1
  }

  fileprivate func release() {
    journalUsers -= 1
    if journalUsers == 0 {
      let waiters = drainWaiters
      drainWaiters.removeAll()
      for waiter in waiters { waiter.resume() }
    }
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
    if let type = try demoItemType(at: directory) {
      guard type == .typeDirectory, try demoItemType(at: workspace) == nil else {
        throw Failure.workspaceNotErased
      }
    }
  }

  private func verifyRealOutsideDemo() throws {
    let support = directory.deletingLastPathComponent().resolvingSymlinksInPath()
    let demoPath = support.appendingPathComponent(directory.lastPathComponent).path
    let recoveryPath = support.appendingPathComponent(recoveryURL.lastPathComponent).path
    let realPath = realJournal.url.resolvingSymlinksInPath().standardizedFileURL.path
    let realParent = realJournal.url.deletingLastPathComponent()
      .resolvingSymlinksInPath().standardizedFileURL.path
    let realInput = realJournal.url.standardizedFileURL.path
    guard
      [realPath, realParent, realInput].allSatisfy({
        $0 != demoPath && !$0.hasPrefix(demoPath + "/") && $0 != recoveryPath
      })
    else { throw JournalError.invalidLocation }
  }

  private func removeIfPresent(_ url: URL) throws {
    if try demoItemType(at: url) != nil {
      try FileManager.default.removeItem(atPath: url.path)
    }
  }

  private func transition(_ session: Session, to phase: Phase) throws -> Session {
    try save(
      Session(
        id: session.id, phase: phase, wasSignedIn: session.wasSignedIn,
        returnLocation: session.returnLocation))
  }

  private func save(_ session: Session, at url: URL? = nil) throws -> Session {
    let url = url ?? recordURL
    let record = Record(
      version: 1, id: session.id, phase: session.phase, wasSignedIn: session.wasSignedIn,
      returnLocation: session.returnLocation)
    try StagedWrite().replace(url, with: JSONEncoder().encode(record))
    try Journal.verifyProtection(at: url)
    return session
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
