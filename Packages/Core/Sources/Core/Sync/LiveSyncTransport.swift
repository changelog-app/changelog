import Foundation

public struct SyncScope: Hashable, Sendable {
  public let accountID: UUID
  public let logID: UUID
  public let practice: Bool

  public init(accountID: UUID, logID: UUID, practice: Bool = true) {
    self.accountID = accountID
    self.logID = logID
    self.practice = practice
  }
}

public struct SyncCursor: Codable, Comparable, Sendable {
  public let createdAt: Date
  public let id: UUID

  public init(createdAt: Date, id: UUID) {
    self.createdAt = createdAt
    self.id = id
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.createdAt, lhs.id.uuidString) < (rhs.createdAt, rhs.id.uuidString)
  }
}

public struct SyncRow: Sendable {
  public let cursor: SyncCursor
  public let line: String

  public init(cursor: SyncCursor, line: String) {
    self.cursor = cursor
    self.line = line
  }
}

/// Everything after a cursor, up to the newest row when the read began. Part of it can hold half
/// an entry, so a reader never passes on less.
public struct SyncPage: Sendable {
  public let scope: SyncScope
  public let rows: [SyncRow]

  public init(scope: SyncScope, rows: [SyncRow]) {
    self.scope = scope
    self.rows = rows
  }
}

public struct SyncUploadReceipt: Sendable {
  public let scope: SyncScope
  /// Fewer than sent: the server refused the request because it holds other text under these IDs.
  public let storedLines: [String]
  public let serverTime: Date?

  public init(scope: SyncScope, storedLines: [String], serverTime: Date?) {
    self.scope = scope
    self.storedLines = storedLines
    self.serverTime = serverTime
  }
}

public struct SyncSummary: Sendable {
  public let lastFeedAtMs: Int64?
  public let lastDiaperAtMs: Int64?
  public let nursingSinceMs: Int64?
  public let nursingBy: UUID?
  public let stamp: CareEvent.HLC
  /// What a widget shows. The server takes it only from a phone that has the whole log.
  public let content: WidgetContent?
  /// The newest entry in the log this phone has.
  public let through: UUID?

  public init(
    lastFeedAtMs: Int64?, lastDiaperAtMs: Int64?, nursingSinceMs: Int64?, nursingBy: UUID?,
    stamp: CareEvent.HLC, content: WidgetContent? = nil, through: UUID? = nil
  ) {
    self.lastFeedAtMs = lastFeedAtMs
    self.lastDiaperAtMs = lastDiaperAtMs
    self.nursingSinceMs = nursingSinceMs
    self.nursingBy = nursingBy
    self.stamp = stamp
    self.content = content
    self.through = through
  }
}

public enum SyncFailure: String, Error {
  case offline, unavailable, authentication, unauthorized, invalidResponse
  /// The log will never take one of these lines, such as another member's entry it doesn't have.
  case refused

  public static func classify(_ error: Error, fallback: Self = .unavailable) -> Self {
    if let failure = error as? Self { return failure }
    guard let network = error as? URLError else { return fallback }
    switch network.code {
    case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return .offline
    default: return .unavailable
    }
  }
}

public protocol LiveSyncTransport: SyncTransport {
  func upload(_ lines: [String], scope: SyncScope) async throws -> SyncUploadReceipt
  /// `summary`: what the log looks like once these lines are in it.
  func upload(
    _ lines: [String], scope: SyncScope, summary: SyncSummary
  ) async throws -> SyncUploadReceipt
  func read(scope: SyncScope, after: SyncCursor?) async throws -> SyncPage
  func putSummary(_ summary: SyncSummary, scope: SyncScope) async throws
  func birthDetails(scope: SyncScope) async throws -> BirthDetailsRow
  /// - Returns: The row afterwards. The server decides about each change once, however often it is
  ///   sent.
  func putBirthDetails(
    _ waiting: WaitingBirthDetails, scope: SyncScope
  ) async throws -> BirthDetailsRow
}

extension LiveSyncTransport {
  public func endSharing(logID: UUID) async throws { throw SyncFailure.unauthorized }
  public func upload(_ lines: [String]) async throws -> Set<UUID> { throw SyncFailure.unauthorized }
  public func upload(
    _ lines: [String], scope: SyncScope, summary: SyncSummary
  ) async throws -> SyncUploadReceipt { try await upload(lines, scope: scope) }
  public func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch {
    throw SyncFailure.unauthorized
  }
}
