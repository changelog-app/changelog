import Foundation

extension Journal {
  static func includeInBackup(_ directory: URL) throws {
    #if canImport(Darwin)
      guard
        try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
          == true
      else { return }
      var backupDirectory = directory
      var values = URLResourceValues()
      values.isExcludedFromBackup = false
      try backupDirectory.setResourceValues(values)
      backupDirectory.removeAllCachedResourceValues()
      guard
        try backupDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
          != true
      else { throw JournalError.protectionUnavailable }
    #endif
  }
}
