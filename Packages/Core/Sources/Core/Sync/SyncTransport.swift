import Foundation

public typealias SyncCursor = Int

public struct SyncBatch: Sendable {
  public let lines: [String]
  public let cursor: SyncCursor?

  public init(lines: [String], cursor: SyncCursor?) {
    self.lines = lines
    self.cursor = cursor
  }
}

public protocol SyncTransport: Sendable {
  func upload(_ lines: [String]) async throws -> Set<UUID>
  func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch
}

/// Each endpoint reads the same ordered log, including its own inserts.
public actor InMemorySyncHub {
  private struct Endpoint: SyncTransport {
    let hub: InMemorySyncHub
    func upload(_ lines: [String]) async throws -> Set<UUID> { try await hub.upload(lines) }
    func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch {
      try await hub.catchUp(after: cursor)
    }
  }

  private enum Fault: Error { case unavailable, invalidLine, invalidCursor }
  private var lines: [String] = []
  private var ids: Set<UUID> = []
  private var uploadFault = false
  private var catchUpFault = false

  public init() {}

  public nonisolated func endpoint(phone _: UUID) -> any SyncTransport { Endpoint(hub: self) }
  public func failNextUpload() { uploadFault = true }
  public func failNextCatchUp() { catchUpFault = true }

  private func upload(_ incoming: [String]) throws -> Set<UUID> {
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

  private func catchUp(after cursor: SyncCursor?) throws -> SyncBatch {
    if catchUpFault {
      catchUpFault = false
      throw Fault.unavailable
    }
    let start = cursor ?? 0
    guard (0...lines.count).contains(start) else { throw Fault.invalidCursor }
    return SyncBatch(lines: Array(lines[start...]), cursor: lines.count)
  }
}
