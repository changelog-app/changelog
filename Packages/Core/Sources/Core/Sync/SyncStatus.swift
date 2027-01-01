import Foundation

public enum Attribution {
  /// Only this phone's caregiver and people in the current log get a name. An entry can come
  /// from an earlier log, even an own one: never guess who logged it.
  public static func name(for author: UUID?, caregiverID: UUID, names: [UUID: String]) -> String? {
    guard let author else { return nil }
    if author == caregiverID { return "you" }
    guard let name = names[author],
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return name
  }
}

public enum SyncStatus: Equatable, Sendable {
  case waiting, synced, failed

  public var text: String {
    switch self {
    case .waiting: "Waiting to sync"
    case .synced: "Synced"
    case .failed: "Couldn't sync. Tap to retry."
    }
  }
}

public enum UnsentEntryIndicator {
  public static func visibleAt(after save: Date) -> Date {
    save.addingTimeInterval(10)
  }

  public static func isVisible(savedAt: Date?, now: Date) -> Bool {
    savedAt.map { now >= visibleAt(after: $0) } ?? true
  }
}

public struct ClockSkewMonitor: Sendable {
  private var previousOutside = false
  public private(set) var warning = false

  public init() {}

  public mutating func record(serverTime: Date, arrival: Date) {
    let outside = abs(serverTime.timeIntervalSince(arrival)) > 120
    warning = outside && previousOutside
    previousOutside = outside
  }
}

public struct SyncDiagnostics: Equatable, Sendable {
  public let lastSync: Date?
  public let pendingCount: Int
  public let heldCount: Int
  public let integrityConflictCount: Int
  /// Uploads in the log this phone can't read, or not all of.
  public let unreadableCount: Int
  public let lastErrorCode: String?
  public let serverMaybePaused: Bool
  public let clockSkewWarning: Bool
  public let status: SyncStatus

  public init(
    lastSync: Date? = nil, pendingCount: Int = 0, heldCount: Int = 0,
    integrityConflictCount: Int = 0, unreadableCount: Int = 0,
    lastErrorCode: String? = nil, serverMaybePaused: Bool = false, clockSkewWarning: Bool = false,
    status: SyncStatus = .waiting
  ) {
    self.lastSync = lastSync
    self.pendingCount = pendingCount
    self.heldCount = heldCount
    self.integrityConflictCount = integrityConflictCount
    self.unreadableCount = unreadableCount
    self.lastErrorCode = lastErrorCode
    self.serverMaybePaused = serverMaybePaused
    self.clockSkewWarning = clockSkewWarning
    self.status = status
  }
}

public struct SyncStateSnapshot: Equatable, Sendable {
  let confirmed: Set<UUID>
  let failed: Set<UUID>
  public let pendingIDs: Set<UUID>
  public let catchUpFailed: Bool
  var passStatus: SyncStatus?
  public internal(set) var sharingEnded = false
  /// The others' widgets lack a box for the newest upload. Worth another pass, not a message.
  public internal(set) var summaryPending = false

  static var ended: Self {
    Self(confirmed: [], failed: [], pendingIDs: [], catchUpFailed: false, sharingEnded: true)
  }

  /// Entries, not events. Nil counts events: the transport demo doesn't group them.
  var pendingEntryCount: Int?
  public var pendingCount: Int { pendingEntryCount ?? pendingIDs.count }

  public func status(for id: UUID) -> SyncStatus {
    if confirmed.contains(id) { return .synced }
    return failed.contains(id) ? .failed : .waiting
  }

  public var aggregate: SyncStatus {
    if let passStatus { return passStatus }
    if !pendingIDs.isDisjoint(with: failed) { return .failed }
    return pendingIDs.isEmpty ? .synced : .waiting
  }
}
