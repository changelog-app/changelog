import Foundation

/// Whole-file replace: verified temp beside the destination, then one atomic rename.
/// Crash leaves the old file or the full new one. Shared with backups (#234).
struct StagedWrite: Sendable {
  enum Stage: CaseIterable, Sendable { case write, synchronize, readBack, swap }

  static let tempPrefix = ".staged-"

  /// Test seam: throwing simulates a failure just before that stage.
  var fault: @Sendable (Stage) throws -> Void = { _ in }

  /// `keepingOriginalAs` leaves the replaced file under that name in the same directory.
  func replace(_ url: URL, with data: Data, keepingOriginalAs backup: String? = nil) throws {
    let manager = FileManager.default
    let temp = url.deletingLastPathComponent()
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
    if manager.fileExists(atPath: url.path) {
      if let backup {
        // A hard link keeps the old file (same inode, same protection) under the backup name.
        try manager.linkItem(
          at: url, to: url.deletingLastPathComponent().appendingPathComponent(backup))
      }
      // rename(2) replaces atomically. Linux Foundation 6.2 replaceItemAt renames the wrong way.
      guard rename(temp.path, url.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } else {
      // First create: fails rather than clobbering a file created meanwhile.
      try manager.moveItem(at: temp, to: url)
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
