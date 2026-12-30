import Core
import Foundation
import Testing

@MainActor
struct NursingEditTests {
  @Test func recordedSideStaysUntilAnotherIsChosen() async throws {
    try await withFeed { store, _, original, change in
      var draft = EntryDraft(original)
      #expect(draft.keepsRecordedSide)
      #expect(draft.shownSide == .both)
      #expect(!draft.isChanged)

      draft.tapSide(.right)
      #expect(draft.replacement == original.value)
      #expect(draft.isChanged)
      #expect(draft.shownSide == .right)
      #expect(draft.shownSplit == nil)
      #expect(draft.splitNotice == "The split will be replaced with one side.")
      #expect(store.issue(in: draft) == nil)

      draft.tapSide(.right)
      #expect(draft.shownSide == nil)
      draft.tapSide(.both)
      #expect(!draft.isChanged)
      #expect(draft.shownSplit == original.nursingSplit)
      draft.chooseSide(.side(.both))
      #expect(draft.splitNotice == "The split will be removed. Both sides stay.")
      draft.tapSide(.both)
      #expect(!draft.isChanged)

      draft.date = change.date - 9
      #expect(
        store.issue(in: draft)
          == .init(
            place: .start, reason: "Start earlier to keep at least 10 seconds on the first side."))
      draft.date = change.date - 10
      #expect(store.issue(in: draft) == nil)
    }
  }

  enum Edit: CaseIterable {
    case pick, reopen, moveTime, shortBoundary
  }

  @Test(arguments: Edit.allCases)
  func storedCorrectionUsesTheRightObservations(_ edit: Edit) async throws {
    try await withFeed { store, journal, original, change in
      let before = try await journal.load()
      var draft = EntryDraft(original)
      switch edit {
      case .pick:
        draft.chooseSide(.side(.right))
        draft.date = change.date - 9
      case .reopen:
        draft.chooseSide(.side(.right))
        draft.setRunning(true, now: .now)
      case .moveTime:
        draft.date -= 60
      case .shortBoundary:
        draft.date = change.date - 9
      }
      let saved = await store.correct(
        original.id, replacement: draft.replacement, expecting: original.value,
        replacingNursingSplit: draft.replacesNursingSplit)
      let after = try await journal.load()
      if edit == .shortBoundary {
        #expect(!saved)
        #expect(after == before)
        return
      }
      #expect(saved)
      let correction = try #require(after.last)
      let expected = before.map(\.id).filter { edit != .pick || $0 != change.id }
      #expect(
        correction.kind
          == .correction(
            entryID: original.id, replacement: draft.replacement, observed: expected))
      #expect(store.entries.first?.shownNursingSide == (edit == .moveTime ? .both : .right))
      #expect((store.entries.first?.nursingSplit != nil) == (edit == .moveTime))
    }
  }

  @Test func failedCorrectionAndTimelineUseProjectedNursingTitle() async throws {
    try await withFeed { store, journal, original, change in
      let title = original.shownLogTitle(in: .milliliters)
      #expect(title == "Nursing, both sides, 18min")
      let observed = try await journal.load().map(\.id)
      let end = change.date + 480
      let replacement = Entry.nursing(start: original.value.date - 60, end: end, side: .right)
      let failed = CareEvent(
        kind: .correction(entryID: original.id, replacement: replacement, observed: observed))
      let preview = try #require(store.failedNursingCorrection(failed))
      #expect(preview.shownValue == .nursing(start: replacement.date, end: end, side: .both))
      #expect(
        failed.failedCorrectionTitle(
          in: .milliliters, growthUnits: .metric, projected: preview)
          == "Edit: Nursing, both sides, 19 minutes total. Left 11 minutes. Right 8 minutes.")
      let failedPick = CareEvent(
        kind: .correction(
          entryID: original.id, replacement: replacement,
          observed: observed.filter { $0 != change.id }))
      let picked = try #require(store.failedNursingCorrection(failedPick))
      #expect(picked.shownNursingSide == .right)
      #expect(picked.nursingSplit == nil)
      #expect(
        failedPick.failedCorrectionTitle(
          in: .milliliters, growthUnits: .metric, projected: picked)
          == "Edit: Nursing, right, 19 minutes")
    }
  }

  private func withFeed(
    _ test: @MainActor (QuickLogStore, Journal, TimelineEntry, CareEvent) async throws -> Void
  ) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let date = Date.now - 1800
    let start = CareEvent(date: date, kind: .nursingStart(side: .left))
    let change = CareEvent(date: date + 600, kind: .nursingSwitch(startID: start.id, side: .right))
    let stop = CareEvent(date: date + 1080, kind: .nursingStop(startID: start.id))
    for event in [start, change, stop] { try await journal.append(event) }
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let original = try #require(store.entries.first)
    try await test(store, journal, original, change)
  }
}
