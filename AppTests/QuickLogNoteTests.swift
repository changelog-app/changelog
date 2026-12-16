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
    #expect(await store.save(.note("Synthetic note")))
  }

  @Test func noteChangesStayUnconfirmedUntilVerified() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl")) { _, _ in Data() }
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let checkup = Date(timeIntervalSinceReferenceDate: 1000)
    #expect(await !store.save(.note("Synthetic first note"), at: checkup))
    #expect(store.entries.isEmpty)
    #expect(store.savedCount == 0)
    #expect(await store.retry())

    let original = try #require(store.entries.first)
    #expect(original.value.date == checkup)
    let edited = Entry.note(date: original.value.date, text: "Synthetic second note")
    #expect(await !store.correct(original.id, replacement: edited))
    #expect(store.entries == [original])
    #expect(store.savedCount == 1)
    #expect(await store.retry())
    #expect(store.entries.first?.value == edited)

    #expect(await !store.correct(original.id, replacement: nil))
    #expect(store.entries.first?.value == edited)
    #expect(store.savedCount == 2)
    #expect(await store.retry())
    #expect(store.entries.isEmpty)
    #expect(store.savedCount == 3)
    #expect(try await journal.load().count == 3)
  }
}
