import Testing

@testable import Core

extension PumpJournalTests {
  @Test(arguments: [true, false])
  func stoppingOneRelaunchedTimerLeavesTheOtherRunning(nursingFirst: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let nurse = CareEvent(kind: .nursingStart(side: .left))
      let pump = CareEvent(kind: .pumpStart)
      try await journal.append(nurse)
      try await journal.append(pump)

      let reopened = Journal(url: url)
      let nurseStop = CareEvent.Kind.nursingStop(startID: nurse.id)
      let pumpStop = CareEvent.Kind.pumpStop(startID: pump.id)
      try await reopened.append(CareEvent(kind: nursingFirst ? nurseStop : pumpStop))
      let remaining = try await Summary(events: reopened.load())
      #expect(remaining.openNursing == (nursingFirst ? nil : nurse))
      #expect(remaining.openPump == (nursingFirst ? pump : nil))

      try await reopened.append(CareEvent(kind: nursingFirst ? pumpStop : nurseStop))
      let finished = try await Summary(events: reopened.load())
      #expect(finished.openNursing == nil && finished.openPump == nil)
    }
  }
}
