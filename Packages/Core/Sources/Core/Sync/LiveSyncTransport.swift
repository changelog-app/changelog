import Foundation

public struct SyncScope: Hashable, Sendable {
  public let accountID: UUID
  public let logID: UUID

  public init(accountID: UUID, logID: UUID) {
    self.accountID = accountID
    self.logID = logID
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

/// Whole entries sealed for the log. The same entries give the same ID, so it's stored once.
public struct OutgoingUpload: Equatable, Sendable {
  public let id: UUID
  public let box: Data
  public let entries: [[String]]

  public init(id: UUID, box: Data, entries: [[String]]) {
    self.id = id
    self.box = box
    self.entries = entries
  }
}

public struct OutgoingUploads: Equatable, Sendable {
  public var uploads: [OutgoingUpload]
  /// Entries that can't be sent. They stay on this phone.
  public var kept: [[String]]

  public init(uploads: [OutgoingUpload] = [], kept: [[String]] = []) {
    self.uploads = uploads
    self.kept = kept
  }
}

public struct UploadAnswer: Equatable, Sendable {
  /// The log had an upload with this ID before.
  public let wasThere: Bool
  public let tookWidgetBox: Bool

  public init(wasThere: Bool, tookWidgetBox: Bool) {
    self.wasThere = wasThere
    self.tookWidgetBox = tookWidgetBox
  }
}

/// Behind: the log has something newer, so catch up first.
public enum WidgetBoxAnswer: Sendable { case done, behind }

public enum SyncFailure: String, Error {
  case offline, unavailable, authentication, unauthorized, invalidResponse
  /// Too many entries from this account for now.
  case limitReached
  /// The key isn't on this phone, or isn't this log's.
  case keyMissing
  /// Before the first unlock.
  case keyNotReadable
  /// The log holds something from a newer version.
  case needsUpdate

  /// Time alone doesn't end it. Opening the app, Retry, a scan or an update may.
  public var needsSomeone: Bool {
    switch self {
    case .keyMissing, .keyNotReadable, .needsUpdate, .invalidResponse: true
    case .offline, .unavailable, .authentication, .unauthorized, .limitReached: false
    }
  }

  public static func classify(_ error: Error, fallback: Self = .unavailable) -> Self {
    if let failure = error as? Self { return failure }
    guard let network = error as? URLError else { return fallback }
    switch network.code {
    case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return .offline
    default: return .unavailable
    }
  }
}

/// One encrypted log for one account. Seals and opens: Core never sees a box's key.
public protocol LiveSyncTransport: Sendable {
  /// About this phone, not only its account: `.none` also if the account came back on another one.
  /// Works without a key.
  func membership(scope: SyncScope) async throws -> MembershipStatus
  /// - Throws: `keyMissing` or `keyNotReadable`.
  func checkKey(scope: SyncScope) async throws
  func read(scope: SyncScope, after: SyncCursor?) async throws -> ArrivedUploads
  /// - Parameters:
  ///   - entries: Each with all lines that belong together.
  ///   - unreadable: Uploads in the log this phone couldn't open.
  func pack(
    _ entries: [[String]], unreadable: Set<UUID>, scope: SyncScope
  ) async throws -> OutgoingUploads
  /// - Parameters:
  ///   - seen: The newest upload this phone has read.
  ///   - widget: What widgets show once this upload is in the log.
  func send(
    _ upload: OutgoingUpload, seen: UUID?, widget: WidgetContent?, scope: SyncScope
  ) async throws -> UploadAnswer
  func putWidgetBox(
    _ content: WidgetContent, through upload: UUID, scope: SyncScope
  ) async throws -> WidgetBoxAnswer
}
