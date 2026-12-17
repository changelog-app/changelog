import Core
import Foundation
import Synchronization
import Testing

final class SnapshotProbe: Sendable {
  enum Call: Equatable {
    case write(feed: Date?, diaper: Date?)
    case reload
  }

  private let storage = Mutex<[Call]>([])
  private let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let written = Mutex<WidgetSnapshot?>(nil)
  var calls: [Call] { storage.withLock { $0 } }
  var snapshot: WidgetSnapshot? { written.withLock { $0 } }

  deinit { try? FileManager.default.removeItem(at: container) }

  func publisher(failingWrite: Bool = false, suite: String? = nil) -> SnapshotPublisher {
    SnapshotPublisher(
      write: { snapshot in
        self.storage.withLock {
          $0.append(.write(feed: snapshot.lastFeedStart, diaper: snapshot.lastDiaper))
        }
        if failingWrite { throw CocoaError(.fileWriteOutOfSpace) }
        try CareWidgetFile.write(snapshot, in: self.container)
        self.written.withLock { $0 = snapshot }
      },
      reload: {
        do {
          let readable = try #require(try CareWidgetFile.read(in: self.container))
          #expect(readable == self.snapshot)
        } catch { Issue.record(error) }
        self.storage.withLock { $0.append(.reload) }
      },
      preferences: {
        SnapshotPublisher.preferences(
          in: suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard)
      })
  }
}

struct CareWidgetFileTests {
  @Test func missingSnapshotIsEmptyButCorruptSnapshotIsUnavailable() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    #expect(try CareWidgetFile.read(in: nil) == nil)
    #expect(try CareWidgetFile.read(in: container) == nil)

    let snapshot = WidgetSnapshot(summary: Summary(events: []), generatedAt: .now)
    try CareWidgetFile.write(snapshot, in: container)
    #expect(try CareWidgetFile.read(in: container) == snapshot)
    let directory = container.appending(path: "Library/Application Support/WidgetSnapshot")
    #expect(
      try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    )
    try Data("invalid".utf8).write(to: directory.appending(path: "snapshot.json"))
    #expect(throws: DecodingError.self) { try CareWidgetFile.read(in: container) }
  }

  @Test func replacingSnapshotKeepsFileProtection() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let start = CareEvent(kind: .nursingStart(side: nil))
    try CareWidgetFile.write(
      WidgetSnapshot(summary: Summary(events: [start]), generatedAt: .now), in: container)
    let empty = WidgetSnapshot(summary: Summary(events: []), generatedAt: .now)
    try CareWidgetFile.write(empty, in: container)
    #expect(try CareWidgetFile.read(in: container) == empty)
    let url = container.appending(path: "Library/Application Support/WidgetSnapshot/snapshot.json")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #if targetEnvironment(simulator)
      if attributes[.protectionKey] == nil { return }
    #endif
    #expect(
      attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
  }
}
