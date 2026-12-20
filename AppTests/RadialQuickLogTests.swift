import Foundation
import Testing

@testable import Core

@MainActor
struct RadialQuickLogTests {
  @Test func undoBackdatedNursingStartThenStartAndStopWithTap() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()

    let start = CareEvent(date: Date.now - 30 * 60, kind: .nursingStart(side: .both))
    try #require(await store.save(start, radialMinutes: 30))
    #expect(store.radialMinutes(for: start.id) == 30)
    let open = try #require(store.entries.first)
    try #require(await store.correct(open.id, replacement: nil, expecting: open.value))
    #expect(store.summary?.openNursing == nil)
    #expect(store.entries.isEmpty)
    try #require(await store.save(.nursingStart(side: nil)))
    let tapStart = try #require(store.summary?.openNursing)
    #expect(store.radialMinutes(for: tapStart.id) == nil)
    #expect(await store.save(.nursingStop(startID: tapStart.id)))
  }
}
