import Foundation

public struct SyncBatch: Sendable {
  public let lines: [String]
  public let cursor: SyncCursor?

  public init(lines: [String], cursor: SyncCursor?) {
    self.lines = lines
    self.cursor = cursor
  }
}

public protocol SyncTransport: MembershipTransport {
  func upload(_ lines: [String]) async throws -> Set<UUID>
  func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch
}

/// Each endpoint reads the same ordered log, including its own inserts.
public actor InMemorySyncHub {
  private struct Endpoint: SyncTransport {
    let hub: InMemorySyncHub
    let phone: UUID
    func upload(_ lines: [String]) async throws -> Set<UUID> { try await hub.upload(lines, phone) }
    func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch {
      try await hub.catchUp(after: cursor, phone)
    }
    func membership(logID: UUID) async throws -> MembershipStatus {
      await hub.status(logID, phone)
    }
    func leave(logID: UUID, joinID: UUID) async throws {
      try await hub.leave(logID, phone, joinID)
    }
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
      try await hub.remove(logID, phone, userID, joinID)
    }
    func endSharing(logID: UUID) async throws {
      try await hub.endSharing(logID, phone)
    }
    func deleteLog(logID: UUID) async throws {
      try await hub.delete(logID, phone)
    }
  }

  public nonisolated let logID: UUID
  private let owner: UUID
  private var members: [UUID: UUID]
  private var ended = false
  private enum Fault: Error { case unavailable, invalidLine, invalidCursor }
  private var lines: [String] = []
  private var ids: Set<UUID> = []
  private var uploadFault = false
  private var catchUpFault = false

  public init(
    logID: UUID = UUID(), owner: UUID = SyncSession.youID,
    members: [UUID: UUID] = [SyncSession.partnerID: SyncSession.partnerID]
  ) {
    self.logID = logID
    self.owner = owner
    self.members = members
    self.members[owner] = owner
  }

  public nonisolated func endpoint(phone: UUID) -> any SyncTransport {
    Endpoint(hub: self, phone: phone)
  }
  public func failNextUpload() { uploadFault = true }
  public func failNextCatchUp() { catchUpFault = true }

  private func status(_ log: UUID, _ phone: UUID) -> MembershipStatus {
    guard !ended, log == logID, members[phone] != nil else { return .none }
    return phone == owner ? .owner : .active
  }

  private func leave(_ log: UUID, _ caller: UUID, _ join: UUID) throws {
    guard status(log, caller) == .active, members[caller] == join else {
      throw SyncFailure.unauthorized
    }
    members[caller] = nil
  }

  private func remove(_ log: UUID, _ caller: UUID, _ target: UUID, _ join: UUID) throws {
    guard status(log, caller) == .owner, target != caller, members[target] == join else {
      throw SyncFailure.unauthorized
    }
    members[target] = nil
  }

  private func endSharing(_ log: UUID, _ caller: UUID) throws {
    guard log == logID, caller == owner, members[owner] != nil else {
      throw SyncFailure.unauthorized
    }
    ended = true
  }

  private func delete(_ log: UUID, _ caller: UUID) throws {
    try endSharing(log, caller)
    members.removeAll()
    lines.removeAll()
    ids.removeAll()
  }

  private func upload(_ incoming: [String], _ caller: UUID) throws -> Set<UUID> {
    guard !ended, members[caller] != nil else { throw SyncFailure.unauthorized }
    if uploadFault {
      uploadFault = false
      throw Fault.unavailable
    }
    let records = try incoming.map { line in
      guard let id = Journal.remoteID(line) else { throw Fault.invalidLine }
      return (id, line)
    }
    for (id, line) in records where ids.insert(id).inserted { lines.append(line) }
    return Set(records.map(\.0))
  }

  private func catchUp(after cursor: SyncCursor?, _ caller: UUID) throws -> SyncBatch {
    guard !ended, members[caller] != nil else { throw SyncFailure.unauthorized }
    if catchUpFault {
      catchUpFault = false
      throw Fault.unavailable
    }
    var start = 0
    if let cursor {
      guard let index = lines.firstIndex(where: { Journal.remoteID($0) == cursor.id }) else {
        throw Fault.invalidCursor
      }
      start = index + 1
    }
    let end = lines.last.flatMap(Journal.remoteID).map {
      SyncCursor(createdAt: Date(timeIntervalSince1970: Double(lines.count)), id: $0)
    }
    return SyncBatch(lines: Array(lines[start...]), cursor: end)
  }
}
