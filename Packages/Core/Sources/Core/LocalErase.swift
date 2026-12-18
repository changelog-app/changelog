import Foundation

public enum LocalErase {
  /// `fileExists` also returns false for unreadable paths. Only ENOENT proves erasure.
  public static func isAbsent(_ url: URL) throws -> Bool {
    do {
      _ = try FileManager.default.attributesOfItem(atPath: url.path)
      return false
    } catch CocoaError.fileReadNoSuchFile {
      return true
    }
  }

  public static func verifyAbsent(_ urls: [URL]) throws {
    for url in urls where try !isAbsent(url) { throw JournalError.verificationFailed }
  }

  public static func remove(_ url: URL) throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      // Retrying after a partial erase is safe.
    }
    try verifyAbsent([url])
  }
}
