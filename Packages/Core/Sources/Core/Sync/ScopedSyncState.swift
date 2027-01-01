import Foundation

/// What this phone knows about its shared log. One verified file per account and log, never read
/// for another one.
struct ScopedSyncState: Codable, Equatable {
  /// The newest upload read. Nil: read the log from its start.
  var cursor: SyncCursor?
  /// This phone's own version of these is in the log. Also of a conflict.
  var confirmed: Set<UUID> = []
  /// The log has another version. Never shrinks: a later copy equal to this phone's changes nothing.
  var conflicts: Set<UUID> = []
  /// Never sent: every phone would refuse it, it's too large, or no attempt is left.
  var kept: Set<UUID> = []
  /// Uploads with a box or a line that failed.
  var unreadable: Set<UUID> = []
  /// Uploads the log was already read again for, from its start.
  var reread: Set<UUID> = []
  /// Widgets have no box for this upload from this phone yet.
  var owedBox: UUID?
  var lastSync: Date?
  /// Lines of entries that would look like someone's running timer. Tried again with later lines.
  var held: [String]?

  /// Widgets elsewhere would count entries this phone can't read or has in another version.
  var maySendBox: Bool { unreadable.isEmpty && conflicts.isEmpty }

  /// Kept entries look like conflicts: the log hasn't this phone's version.
  var conflictCount: Int { conflicts.union(kept).count }

  mutating func note(_ uploads: [ArrivedUpload]) {
    for upload in uploads {
      if upload.isWhole {
        unreadable.remove(upload.position.id)
      } else {
        unreadable.insert(upload.position.id)
      }
    }
    guard let last = uploads.last?.position, cursor.map({ $0 < last }) != false else { return }
    (cursor, owedBox) = (last, last.id)
  }
}
