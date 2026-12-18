import Core
import Foundation
import Testing

struct CareWidgetFileTests {
  @Test func practiceWidgetHoldsFutureCorrectionUntilEligible() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let now = Date(timeIntervalSince1970: 1_767_582_000)
    let diaper = CareEvent(date: now, kind: .diaper(.wet))
    let corrected = now.addingTimeInterval(-300)
    let future = CareEvent(
      date: now,
      kind: .correction(
        entryID: diaper.id, replacement: .diaper(date: corrected, kind: .wet), observed: [diaper.id]
      ),
      hlc: .init(wall: 1_767_582_000_000 + 25 * 3_600_000, counter: 0))
    let events = [diaper, future]
    #expect(try CareWidgetFile.writePractice(events, in: container, now: now))
    #expect(try CareWidgetFile.widgetSnapshot(in: container)?.lastDiaper == now)
    #expect(try CareWidgetFile.writePractice(events, in: container, now: now + 26 * 3_600))
    #expect(try CareWidgetFile.widgetSnapshot(in: container)?.lastDiaper == corrected)
  }

  @Test func clearingPracticeRevealsUntouchedLocalSnapshot() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let local = WidgetSnapshot(summary: Summary(events: []), generatedAt: .distantPast)
    let practice = WidgetSnapshot(
      summary: Summary(events: [CareEvent(kind: .diaper(.wet))]), generatedAt: .now)
    try CareWidgetFile.write(local, in: container)
    try CareWidgetFile.write(practice, in: container, practice: true)
    #expect(try CareWidgetFile.widgetSnapshot(in: container) == practice)
    try CareWidgetFile.clearPractice(in: container)
    #expect(try CareWidgetFile.widgetSnapshot(in: container) == local)
  }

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
