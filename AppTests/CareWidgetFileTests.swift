import Core
import Foundation
import Testing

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
