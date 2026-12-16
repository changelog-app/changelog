import Foundation
import Testing

@testable import Core

@MainActor
struct QuickLogNoteTests {
  @Test(arguments: [CareEvent.Kind.growth(GrowthMeasurement()), .note(" \n ")])
  func invalidEntryDoesNotBlockNextSave(kind: CareEvent.Kind) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await !store.save(kind))
    #expect(store.phase == .ready)
    guard case .rejected = store.banner else {
      Issue.record("Expected a validation error, not a retry")
      return
    }
    #expect(try await journal.load().isEmpty)
    #expect(store.failures.isEmpty)
    #expect(await store.save(.note("Synthetic note")))
  }

  @Test func landedNoteChangesAppearInTimelineBeforeRetryConfirmsThem() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl")) { _, _ in Data() }
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let checkup = Date(timeIntervalSinceReferenceDate: 1000)
    let note = CareEvent(date: checkup, kind: .note("Synthetic first note"))
    #expect(await !store.save(note))
    let original = try #require(store.entries.first)
    #expect(original.id == note.id)
    #expect(original.value == .note(date: checkup, text: "Synthetic first note"))
    #expect(store.failures == [note])
    #expect(store.savedCount == 0)
    #expect(await store.retry(note.id))
    #expect(store.banner == .saved(note))

    let edited = Entry.note(date: checkup, text: "Synthetic second note")
    let editID = UUID()
    #expect(
      await !store.correct(note.id, replacement: edited, expecting: original.value, eventID: editID)
    )
    #expect(store.entries.first?.value == edited)
    #expect(store.failures.map(\.id) == [editID])
    #expect(store.savedCount == 1)
    #expect(await store.retry(editID))

    let deleteID = UUID()
    #expect(await !store.correct(note.id, replacement: nil, expecting: edited, eventID: deleteID))
    #expect(store.entries.isEmpty)
    #expect(store.undoEntry == nil)
    #expect(store.failures.map(\.id) == [deleteID])
    #expect(store.savedCount == 2)
    #expect(await store.retry(deleteID))
    #expect(store.entries.isEmpty)
    #expect(store.undoEntry?.value == edited)
    #expect(store.failures.isEmpty)
    #expect(store.savedCount == 3)
    let history = try await journal.load()
    try #require(history.map(\.id) == [note.id, editID, deleteID])
    #expect(
      history[1].kind == .correction(entryID: note.id, replacement: edited, observed: [note.id]))
    #expect(
      history[2].kind
        == .correction(entryID: note.id, replacement: nil, observed: [note.id, editID]))
  }
}
