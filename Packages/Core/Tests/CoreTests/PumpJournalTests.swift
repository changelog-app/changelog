import Foundation
import Testing

@testable import Core

struct PumpJournalTests {
  @Test func growthAndNoteEditsPreserveAnOldPumpOnReplay() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      let growth = CareEvent(kind: .growth(.init(weight: .init(value: 4, unit: .kilograms))))
      let note = CareEvent(kind: .note("First draft"))
      let revised = Entry.note(date: note.date, text: "Revised draft")
      try await journal.appendUnchecked(pump)
      for event in [growth, note] { try await journal.append(event) }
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
      #expect(summary.nextFeedEstimate(intervalMinutes: 150) == .noFeed)
    }
  }

  @Test func stalePumpEditorCannotReopenStoppedSessionOrDeleteIt() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pump = CareEvent(kind: .pumpStart)
      try await journal.appendUnchecked(pump)
      let observed = Entry.pumping(start: pump.date)
      let stop = CareEvent(kind: .pumpStop(startID: pump.id))
      try await journal.appendUnchecked(stop)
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

  @Test func aPumpTimerCannotStartStopOrReopen() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let done = CareEvent(kind: .pumpStart)
      let stop = CareEvent(kind: .pumpStop(startID: done.id))
      let running = CareEvent(kind: .pumpStart)
      try await journal.appendUnchecked(done, stop, running)
      let bytes = try Data(contentsOf: url)
      for kind in [CareEvent.Kind.pumpStart, .pumpStop(startID: running.id)] {
        await #expect(throws: JournalError.invalidPumpTransition) {
          try await journal.append(CareEvent(kind: kind))
        }
      }
      await #expect(throws: JournalError.invalidStopUndo) {
        try await journal.append(CareEvent(kind: .stopUndone(stopID: stop.id)))
      }
      #expect(try await journal.stopObserved(nursingID: running.id, at: Date()) == nil)
      #expect(try await journal.openTimers().isEmpty)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func nursingStopRequiresVerifiedReadback() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let nurse = CareEvent(kind: .nursingStart(side: nil))
      try await journal.append(nurse)
      let faulty = Journal(url: url, readBack: { _, _ in Data() })
      await #expect(throws: JournalError.verificationFailed) {
        try await faulty.stopObserved(nursingID: nurse.id, at: Date())
      }
      #expect(try await journal.load().count == 2)
      #expect(try await journal.stopObserved(nursingID: nurse.id, at: Date()) == nil)
    }
  }

  @Test func pumpAmountsAreBoundToActiveStopAndRetainedAfterRelaunch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = CareEvent(kind: .pumpStart)
      try await journal.appendUnchecked(start)
      let stop = CareEvent(kind: .pumpStop(startID: start.id))
      try await journal.appendUnchecked(stop)
      let amount = Volume(value: 90, unit: .milliliters)
      func attach(_ id: UUID, _ value: Volume) -> CareEvent {
        CareEvent(kind: .pumpAmount(stopID: id, amount: value))
      }
      await #expect(throws: JournalError.invalidPumpTransition) {
        try await journal.append(attach(start.id, amount))
      }
      try await journal.appendUnchecked(CareEvent(kind: .stopUndone(stopID: stop.id)))
      let final = CareEvent(kind: .pumpStop(startID: start.id))
      try await journal.appendUnchecked(final)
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
