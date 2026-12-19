import Foundation
protocol ActivityAttributes: Codable {}
enum CareWidgetFile { static let storeURL: URL? = nil }
enum JournalError: Error { case verificationFailed }
import Foundation

public struct LocalErase: Sendable {
  private let storeURLs: [URL]

  public init(storeURLs: [URL]) { self.storeURLs = storeURLs }

  /// Never start deleting journal data while a writer or local credential can still use it.
  @MainActor
  public func run(
    stopSync: () async -> Void, drainWrites: () async -> Void,
    eraseCredentials: () async throws -> Void, verifyCredentials: () throws -> Void,
    eraseStores: () async throws -> Void
  ) async throws {
    await stopSync()
    await drainWrites()
    try await eraseCredentials()
    try verifyCredentials()
    try await eraseStores()
    try Self.verifyAbsent(storeURLs)
    // Store cleanup can suspend. Check credentials again before reporting success.
    try verifyCredentials()
  }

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
import Foundation

struct FeedTimerAttributes: ActivityAttributes {
  let sessionID: String
  let byID: String

  struct ContentState: Codable, Hashable {
    let startedAtMs: Int
    let endedAtMs: Int?
  }
}

enum FeedTimerKind: String, Sendable {
  case nursing, pumping
}

enum FeedTimerKindCache {
  // Keep the cache inside the verified widget erase boundary.
  private static var directory: URL? { CareWidgetFile.storeURL?.appending(path: "TimerKinds") }

  private static func file(for identifier: String, in directory: URL?) throws -> URL {
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    guard let uuid = UUID(uuidString: identifier) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    return directory.appending(path: uuid.uuidString.lowercased())
  }

  static func resolve(identifier: String, in directory: URL? = directory) -> FeedTimerKind? {
    guard let raw = try? String(contentsOf: file(for: identifier, in: directory), encoding: .utf8)
    else {
      return nil
    }
    return FeedTimerKind(rawValue: raw)
  }

  static func store(_ kind: FeedTimerKind, for identifier: String, in directory: URL? = directory)
    throws
  {
    let url = try file(for: identifier, in: directory)
    var parent = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try parent.setResourceValues(values)
    try Data(kind.rawValue.utf8).write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func remove(for identifier: String, in directory: URL? = directory) throws {
    try LocalErase.remove(file(for: identifier, in: directory))
  }

  static func removeClosed(_ ids: Set<UUID>, in directory: URL? = directory) throws {
    guard !ids.isEmpty else { return }
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.fileResourceTypeKey])
    } catch CocoaError.fileReadNoSuchFile {
      return
    }
    for file in files {
      guard let id = UUID(uuidString: file.lastPathComponent), ids.contains(id),
        try file.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType == .regular
      else { continue }
      try LocalErase.remove(file)
    }
  }

  static func erase(in directory: URL? = directory) throws {
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    try LocalErase.remove(directory)
  }
}
