import Foundation
import Testing

@testable import Core

struct PumpJournalTests {
  @Test func growthAndNoteEditsPreserveRunningPumpOnReplay() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      let growth = CareEvent(kind: .growth(.init(weight: .init(value: 4, unit: .kilograms))))
      let note = CareEvent(kind: .note("First draft"))
      let revised = Entry.note(date: note.date, text: "Revised draft")
      for event in [pump, growth, note] { try await journal.append(event) }
      try await journal.append(CareEvent(kind: .correction(entryID: note.id, replacement: revised)))
      for (id, value) in [(pump.id, revised), (growth.id, Entry.pumping(start: pump.date))] {
        await #expect(throws: JournalError.invalidCorrection(.kindMismatch)) {
          try await journal.append(CareEvent(kind: .correction(entryID: id, replacement: value)))
        }
      }
      let timeline = try await Timeline(events: Journal(url: url).load())
      #expect(timeline.entries.map(\.id) == [pump.id, note.id, growth.id])
      #expect(timeline.entries[1].value == revised)
      let summary = Summary(timeline: timeline)
      #expect(summary.openPump == pump)
      #expect(summary.nextFeedEstimate(intervalMinutes: 150) == .noFeed)
    }
  }

  @Test func stalePumpEditorCannotReopenStoppedSessionOrDeleteIt() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      try await journal.append(pump)
      let observed = Entry.pumping(start: pump.date)
      let stop = CareEvent(kind: .pumpStop(startID: pump.id))
      try await journal.append(stop)
      for replacement in [observed, nil] {
        let edit = CareEvent(kind: .correction(entryID: pump.id, replacement: replacement))
        await #expect(throws: JournalError.invalidCorrection(.entryChanged)) {
          try await journal.append(edit, expecting: observed)
        }
      }
      #expect(try await journal.load() == [pump, stop])
      let finished = try #require(try await Summary(events: journal.load()).lastPump?.value)
      let delete = CareEvent(kind: .correction(entryID: pump.id, replacement: nil))
      try await journal.append(delete, expecting: finished)
      #expect(try await Timeline(events: journal.load()).entries.isEmpty)
    }
  }

  @Test func concurrentPumpAndNursingPersistAndUndoIndependently() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      let nurse = CareEvent(kind: .nursingStart(side: .left))
      try await journal.append(pump)
      try await journal.append(nurse)
      await #expect(throws: JournalError.invalidPumpTransition) {
        try await journal.append(CareEvent(kind: .pumpStart))
      }
      let reopened = Journal(url: url)
      let running = try await Timeline(events: reopened.load())
      #expect(running.entries.map(\.id) == [nurse.id, pump.id])
      #expect(Summary(timeline: running).openNursing == nurse)
      #expect(Summary(timeline: running).openPump == pump)
      let end = Date()
      let author = UUID()
      let stops = try await reopened.stopObserved(
        nursingID: nurse.id, pumpID: pump.id, at: end, author: author)
      #expect(stops.map(\.by) == [author, author])
      #expect(stops.map(\.kind) == [.nursingStop(startID: nurse.id), .pumpStop(startID: pump.id)])
      let lines = try Data(contentsOf: url).split(separator: 0x0A)
      #expect(
        try lines.map { try JSONDecoder().decode(CareEvent.self, from: $0) } == [pump, nurse]
          + stops)
      let finished = try await Summary(events: journal.load())
      #expect(finished.openNursing == nil && finished.openPump == nil)
      let stopTime = stops[0].date
      #expect(finished.lastNursingEnd == stopTime)
      let elapsed = stopTime.timeIntervalSince(pump.date)
      #expect(finished.lastPump?.value == .pump(end: stopTime, amount: nil, duration: elapsed))
      try await journal.append(CareEvent(kind: .stopUndone(stopID: stops[1].id)))
      #expect(try await Summary(events: reopened.load()).openPump == pump)
      await #expect(throws: JournalError.invalidStopUndo) {
        try await journal.append(CareEvent(kind: .stopUndone(stopID: stops[1].id)))
      }
      try await journal.append(CareEvent(kind: .stopUndone(stopID: stops[0].id)))
      #expect(try await Summary(events: reopened.load()).openNursing == nurse)
      let accepted = try await journal.stopObserved(nursingID: UUID(), pumpID: pump.id, at: Date())
      #expect(accepted.map(\.kind) == [.pumpStop(startID: pump.id)])
      let replacement = CareEvent(kind: .pumpStart)
      try await journal.append(replacement)
      await #expect(throws: JournalError.invalidStopUndo) {
        try await journal.append(CareEvent(kind: .stopUndone(stopID: accepted[0].id)))
      }
      #expect(try await journal.stopObserved(nursingID: nil, pumpID: pump.id, at: Date()).isEmpty)
      #expect(try await Summary(events: reopened.load()).openPump == replacement)
    }
  }

  @Test func pairStopRequiresVerifiedReadbackAndRepairsTornLegacyPair() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      let nurse = CareEvent(kind: .nursingStart(side: nil))
      try await journal.append(pump)
      try await journal.append(nurse)
      let unknown = #"{"v":3, "id":"abcdef00-0000-4000-8000-000000000001","extra":",}"}"#
      let prefix = try Data(contentsOf: url) + Data((unknown + "\n").utf8)
      try prefix.write(to: url)
      let faulty = Journal(url: url, readBack: { _, _ in Data() })
      await #expect(throws: JournalError.verificationFailed) {
        try await faulty.stopObserved(nursingID: nurse.id, pumpID: pump.id, at: Date())
      }
      let committed = try await journal.load()
      #expect(committed.count == 4)
      let date = nurse.date.timeIntervalSinceReferenceDate + 1.000125
      let legacy = """
        {"date":\(date),"nursingStartID":"\(nurse.id)","pumpStartID":"\(pump.id)",\
        "nursingStopID":"\(committed[2].id)","pumpStopID":"\(committed[3].id)"}
        """
      try (prefix + Data((legacy + "\n").utf8)).write(to: url)
      let oldStops = try await journal.load().suffix(2)
      #expect(oldStops.map(\.kind) == committed.suffix(2).map(\.kind))
      #expect(oldStops.allSatisfy { $0.date.timeIntervalSinceReferenceDate == date })
      try (prefix + Data(legacy.utf8)).write(to: url)
      #expect(try await journal.load() == [pump, nurse])
      let stops = try await journal.stopObserved(nursingID: nurse.id, pumpID: pump.id, at: Date())
      #expect(try await journal.load() == [pump, nurse] + stops)
      #expect(try Data(contentsOf: url).starts(with: prefix))
      #expect(try await journal.skippedLineCount() == 1)
    }
  }

  @Test func pumpAmountsAreBoundToActiveStopAndRetainedAfterRelaunch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = CareEvent(kind: .pumpStart)
      try await journal.append(start)
      let stop = CareEvent(kind: .pumpStop(startID: start.id))
      try await journal.append(stop)
      let amount = Volume(value: 90, unit: .milliliters)
      func attach(_ id: UUID, _ value: Volume) -> CareEvent {
        CareEvent(kind: .pumpAmount(stopID: id, amount: value))
      }
      await #expect(throws: JournalError.invalidPumpTransition) {
        try await journal.append(attach(start.id, amount))
      }
      try await journal.append(CareEvent(kind: .stopUndone(stopID: stop.id)))
      let final = CareEvent(kind: .pumpStop(startID: start.id))
      try await journal.append(final)
      await #expect(throws: JournalError.invalidPumpTransition) {
        try await journal.append(attach(stop.id, amount))
      }
      let later = CareEvent(kind: .pump(amount: nil, duration: nil))
      try await journal.append(later)
      try await journal.append(attach(final.id, Volume(value: 2, unit: .fluidOunces)))
      try await journal.append(attach(final.id, amount))
      let timeline = try await Timeline(events: Journal(url: url).load())
      #expect(timeline.pumpAmountTarget(for: start.id) == final.id)
      #expect(timeline.pumpAmountTarget(for: later.id) == later.id)
      let summary = Summary(timeline: timeline)
      #expect(summary.lastPump?.id == later.id)
      #expect(summary.lastPump?.value == .pump(end: later.date, amount: nil, duration: nil))
      #expect(summary.lastPumpAmount == amount)
      try await journal.append(CareEvent(kind: .correction(entryID: start.id, replacement: nil)))
      await #expect(throws: JournalError.invalidPumpTransition) {
        try await journal.append(attach(final.id, amount))
      }
    }
  }
}
