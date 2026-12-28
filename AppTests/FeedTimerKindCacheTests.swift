import Foundation
import Testing

struct FeedTimerKindCacheTests {
  @Test func closedSessionsRemoveOnlyMatchingCachedFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let closed = UUID()
    let otherJournal = UUID()
    let subdirectory = UUID()
    let closedIDs: Set<UUID> = [closed, UUID(), subdirectory]

    try FeedTimerKindCache.removeClosed(closedIDs, in: directory)
    try FeedTimerKindCache.store(.nursing, for: closed.uuidString, in: directory)
    try FeedTimerKindCache.store(.nursing, for: otherJournal.uuidString, in: directory)
    let folder = directory.appending(path: subdirectory.uuidString.lowercased())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let unrelated = directory.appending(path: "other")
    try Data("keep".utf8).write(to: unrelated)

    try FeedTimerKindCache.removeClosed(closedIDs, in: directory)
    #expect(FeedTimerKindCache.resolve(identifier: closed.uuidString, in: directory) == nil)
    #expect(
      FeedTimerKindCache.resolve(identifier: otherJournal.uuidString, in: directory) == .nursing)
    #expect(FileManager.default.fileExists(atPath: folder.path))
    #expect(try Data(contentsOf: unrelated) == Data("keep".utf8))
  }

  @Test func storesOnlyKindAndTreatsUnreadableOrUnknownKindsAsMissing() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let identifier = UUID().uuidString
    func resolve() -> FeedTimerKind? {
      FeedTimerKindCache.resolve(identifier: identifier, in: directory)
    }

    #expect(resolve() == nil)
    try FeedTimerKindCache.store(.nursing, for: identifier.lowercased(), in: directory)
    #expect(resolve() == .nursing)
    let file = directory.appending(path: identifier.lowercased())
    #expect(try Data(contentsOf: file) == Data("nursing".utf8))
    // Older versions also stored "pumping".
    for kind in ["unknown", "pumping"] {
      try Data(kind.utf8).write(to: file)
      #expect(resolve() == nil)
    }
    #expect(throws: CocoaError.self) {
      try FeedTimerKindCache.store(.nursing, for: "../other", in: directory)
    }
    try FeedTimerKindCache.remove(for: identifier, in: directory)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try FeedTimerKindCache.store(.nursing, for: identifier, in: directory)
    try FeedTimerKindCache.erase(in: directory)
    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }
}
