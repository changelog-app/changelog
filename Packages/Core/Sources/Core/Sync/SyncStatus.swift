import Foundation

public enum Attribution {
  public static func name(for author: UUID?, caregiverID: UUID, names: [UUID: String]) -> String? {
    guard let author else { return nil }
    if author == caregiverID { return "you" }
    if let name = names[author], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return name
    }
    return "Partner"
  }
}

public enum SyncStatus: Equatable, Sendable {
  case waiting, synced, failed
}

public struct SyncStateSnapshot: Equatable, Sendable {
  let confirmed: Set<UUID>
  let failed: Set<UUID>
  public let pendingIDs: Set<UUID>
  public let catchUpFailed: Bool

  public var pendingCount: Int { pendingIDs.count }

  public func status(for id: UUID) -> SyncStatus {
    if confirmed.contains(id) { return .synced }
    return failed.contains(id) ? .failed : .waiting
  }

  public var aggregate: SyncStatus {
    if !pendingIDs.isDisjoint(with: failed) { return .failed }
    return pendingIDs.isEmpty ? .synced : .waiting
  }
}
