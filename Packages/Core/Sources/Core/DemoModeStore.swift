import Foundation

/// Private on-disk mode authority. Use one instance per application support directory.
public actor DemoModeStore {
  public enum Phase: String, Codable, Sendable { case entering, active, ending }

  public struct Session: Equatable, Sendable {
    public let id: UUID
    public let phase: Phase
    public let wasSignedIn: Bool
  }

  public enum Failure: Error, Equatable {
    case transitionInProgress, staleSession, unreadableRecord, workspaceNotErased
  }

  private struct Record: Codable {
    let version: Int
    let id: UUID
    let phase: Phase
    let wasSignedIn: Bool
  }

  private let directory: URL
  private var recordURL: URL { directory.appendingPathComponent("state.json") }
  private var workspace: URL { directory.appendingPathComponent("Workspace", isDirectory: true) }
  private var journalURL: URL { workspace.appendingPathComponent("events.jsonl") }

  public init(applicationSupport: URL) {
    directory = applicationSupport.appendingPathComponent("DemoMode", isDirectory: true)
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
      guard record.version == 1 else { throw Failure.unreadableRecord }
      return Session(id: record.id, phase: record.phase, wasSignedIn: record.wasSignedIn)
    } catch {
      throw Failure.unreadableRecord
    }
  }

  /// Persist entry before suspending the real session. Interrupted entry can roll back via cleanup.
  @discardableResult
  public func beginEntry(wasSignedIn: Bool) throws -> Session {
    guard try current() == nil else { throw Failure.transitionInProgress }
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
    return try save(Session(id: UUID(), phase: .entering, wasSignedIn: wasSignedIn))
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
      history.events.allSatisfy({ $0.by == id })
    else { throw JournalError.verificationFailed }
    _ = try transition(session, to: .active)
  }

  /// Persist exit before draining in-flight work and clearing demo resources.
  public func beginExit(_ id: UUID) throws {
    _ = try transition(require(id, phase: .active), to: .ending)
  }

  /// Call after draining demo writers. Includes journal sidecars and any staged writes.
  public func eraseWorkspace(_ id: UUID) throws {
    _ = try requireCleanup(id)
    if try itemType(at: workspace) != nil {
      try FileManager.default.removeItem(at: workspace)
    }
    try verifyErased()
  }

  /// Call after all other demo resources are erased and the real widget mode is restored.
  public func finishCleanup(_ id: UUID) throws {
    _ = try requireCleanup(id)
    try verifyErased()
    try StagedWrite.removeStrayTemps(in: directory)
    try FileManager.default.removeItem(at: recordURL)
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
    try save(Session(id: session.id, phase: phase, wasSignedIn: session.wasSignedIn))
  }

  private func save(_ session: Session) throws -> Session {
    let record = Record(
      version: 1, id: session.id, phase: session.phase, wasSignedIn: session.wasSignedIn)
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
      (23_400, formula),
      (14_400, formula),
      (5_400, formula),
      (2_700, .diaper(.wet)),
    ]
    return entries.map { age, kind in
      CareEvent(date: now.addingTimeInterval(-age), kind: kind, by: author)
    }
  }
}
