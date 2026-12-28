import Foundation

extension Journal {
  /// A background timer wake must not recreate an erased journal.
  public func openTimerIDs() throws -> Set<UUID> {
    Set(try openTimers().map(\.id))
  }

  /// Nursing only. Older logs can still hold an unfinished pump, which is no timer.
  public func openTimers() throws -> [Timeline.Session] {
    do {
      let events = try Self.replay(Data(contentsOf: url)).events
      return Timeline(events: events, now: now()).openSessions.filter { $0.kind == .nursing }
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
  }
}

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
