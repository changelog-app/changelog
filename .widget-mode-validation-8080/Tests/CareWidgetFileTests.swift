import Core
import Foundation
import Testing
struct CareWidgetFileTests {
  @Test func practiceSwitchHidesSeededSnapshotWithoutAJournalWrite() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let event = CareEvent(kind: .diaper(.wet))
    let real = WidgetSnapshot(summary: Summary(events: [event]), generatedAt: .now)
    try CareWidgetFile.write(real, in: container)
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    var reloads = 0
    try CareWidgetFile.select(.real, in: container) { reloads += 1 }
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == real)
    try CareWidgetFile.select(.practice, in: container) { reloads += 1 }
    try CareWidgetFile.select(.practice, in: container) { reloads += 1 }

    let entry = CareWidgetProvider {
      try CareWidgetFile.selectedSnapshot(in: container) { _ in
        Issue.record("Practice read the real snapshot")
        return real
      }
    }.entry(isPreview: false)
    guard case .ready(let practice) = entry.content else {
      Issue.record("Practice must have a label before the first save")
      return
    }
    #expect(practice.practice == true)
    #expect(practice.lastDiaper == nil)
    #expect(entry.isEmptyPractice)
    #expect(entry.timeline.entries.count == 1)

    try CareWidgetFile.select(.real, in: container) { reloads += 1 }
    #expect(reloads == 3)
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == real)
  }

  @Test func missingOrCorruptModeNeverAuthorizesRealReads() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let directory = container.appending(path: "Library/Application Support/WidgetSnapshot")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let legacy = Data(#"{"lastDiaper":60,"generatedAt":120}"#.utf8)
    try legacy.write(to: directory.appending(path: "snapshot.json"))
    func readSelected() throws -> WidgetSnapshot? {
      try CareWidgetFile.selectedSnapshot(in: container) { _ in
        Issue.record("Unknown mode read the real snapshot")
        return nil
      }
    }
    #expect(try readSelected() == nil)
    try CareWidgetFile.select(.practice, in: container) {}
    let url = container.appending(path: "Library/Application Support/WidgetMode/mode.json")
    try FileManager.default.removeItem(at: url)
    #expect(try readSelected() == nil)
    try Data("invalid".utf8).write(to: url)
    #expect(throws: DecodingError.self) { try readSelected() }
    try FileManager.default.removeItem(at: url.deletingLastPathComponent())
    #expect(try readSelected() == nil)
    try CareWidgetFile.select(.real, in: container) {}
    #expect(
      try CareWidgetFile.selectedSnapshot(in: container)?.lastDiaper
        == Date(timeIntervalSinceReferenceDate: 60))
  }

}
