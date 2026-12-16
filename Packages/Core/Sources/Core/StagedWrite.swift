import Foundation

/// Whole-file replace: verified temp beside the destination, then one atomic swap.
/// Crash leaves the old file or the full new one. Shared with backups (#234).
struct StagedWrite: Sendable {
  enum Stage: CaseIterable, Sendable { case write, synchronize, readBack, swap }

  static let tempPrefix = ".staged-"

  /// Test seam: throwing simulates a failure just before that stage.
  var fault: @Sendable (Stage) throws -> Void = { _ in }

  /// `keepingOriginalAs` leaves the replaced file under that name in the same directory.
  func replace(_ destination: URL, with data: Data, keepingOriginalAs backup: String? = nil)
    throws
  {
    let manager = FileManager.default
    let temp = destination.deletingLastPathComponent()
      .appendingPathComponent(Self.tempPrefix + UUID().uuidString)
    defer { try? manager.removeItem(at: temp) }
    try fault(.write)
    #if os(iOS)
      try data.write(
        to: temp,
        options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
    #else
      try data.write(to: temp, options: .withoutOverwriting)
    #endif
    try fault(.synchronize)
    let handle = try FileHandle(forUpdating: temp)
    defer { try? handle.close() }
    try handle.synchronize()
    try fault(.readBack)
    guard try Data(contentsOf: temp) == data else { throw JournalError.verificationFailed }
    try fault(.swap)
    if manager.fileExists(atPath: destination.path) {
      _ = try manager.replaceItemAt(
        destination, withItemAt: temp, backupItemName: backup,
        options: backup == nil ? [] : .withoutDeletingBackupItem)
    } else {
      // rename(2): atomic, and fails rather than clobbering a file created meanwhile.
      try manager.moveItem(at: temp, to: destination)
    }
  }

  /// Temps left by a crash before the swap. Only safe in a directory no other writer uses.
  static func removeStrayTemps(in directory: URL) throws {
    let manager = FileManager.default
    for name in try manager.contentsOfDirectory(atPath: directory.path)
    where name.hasPrefix(tempPrefix) {
      try manager.removeItem(at: directory.appendingPathComponent(name))
    }
  }
}
