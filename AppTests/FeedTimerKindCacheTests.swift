import Foundation
import Testing

struct FeedTimerKindCacheTests {
  @Test func storesOnlyKindAndTreatsUnreadableOrUnknownKindsAsMissing() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let identifier = UUID().uuidString
    func resolve() -> FeedTimerKind? {
      FeedTimerKindCache.resolve(identifier: identifier, in: directory)
    }

    #expect(resolve() == nil)
    try FeedTimerKindCache.store(.pumping, for: identifier.lowercased(), in: directory)
    #expect(resolve() == .pumping)
    let file = directory.appending(path: identifier.lowercased())
    #expect(try Data(contentsOf: file) == Data("pumping".utf8))
    try Data("unknown".utf8).write(to: file)
    #expect(resolve() == nil)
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
