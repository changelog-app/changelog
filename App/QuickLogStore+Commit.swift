import Core
import Foundation

enum BackupStoreError: Error { case notReady }

struct RestoredSnapshot: Sendable {
  let events: [CareEvent]
  let timeline: Timeline
  let summary: Summary

  init(_ events: [CareEvent]) {
    self.events = events
    timeline = Timeline(events: events)
    summary = Summary(timeline: timeline)
  }
}

extension QuickLogStore {
  typealias JournalWrite =
    @MainActor (Journal, SnapshotPublisher) async throws -> (Int, RestoredSnapshot?)

  static func message(for error: CorrectionError) -> String {
    switch error {
    case .endBeforeStart: "The session can't end before it starts."
    case .inFuture: "Choose a time that isn't in the future."
    case .overlapsNursing: "This feed overlaps another nursing session."
    case .overlapsPump: "This pump overlaps another pumping session."
    case .unknownEntry: "This entry couldn't be found."
    case .kindMismatch: "This entry can't change to that kind."
    case .invalidGrowth: "Enter at least one measurement. Each value must be greater than zero."
    case .invalidNote: "Enter a note of 1 to \(NoteText.maxLength) characters."
    case .entryChanged: "This entry changed. Reopen it to see the latest details."
    }
  }

  static func readBackup(
    journal: isolated Journal, volumeUnit: VolumeUnit, growthUnits: GrowthUnits
  ) throws -> Backup {
    try Backup(
      events: journal.eventsForBackup(), volumeUnit: volumeUnit, growthUnits: growthUnits)
  }

  static func restore(
    _ events: [CareEvent], journal: isolated Journal, publisher: SnapshotPublisher
  ) throws -> (Int, RestoredSnapshot?) {
    let count = try journal.restore(events)
    return snapshotAfterWrite(count, journal: journal, publisher: publisher)
  }

  static func confirmImport(
    _ preview: HuckleberryPreview, journal: isolated Journal, publisher: SnapshotPublisher
  ) throws -> (Int, RestoredSnapshot?) {
    let count = try journal.confirmImport(preview)
    return snapshotAfterWrite(count, journal: journal, publisher: publisher)
  }

  private static func snapshotAfterWrite(
    _ count: Int, journal: isolated Journal, publisher: SnapshotPublisher
  ) -> (Int, RestoredSnapshot?) {
    // A later reload failure must not turn a verified write into a failed write.
    guard let snapshot = try? RestoredSnapshot(journal.load()) else { return (count, nil) }
    publisher.publish(snapshot.summary)
    return (count, snapshot)
  }

  static func snapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?
  ) throws -> [CareEvent] {
    // One synchronized replay for the batch; publish only from this journal turn.
    let events = try journal.load(recovering: pending.first)
    for event in pending.dropFirst()
    where events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    if pending.isEmpty || pending.contains(where: events.contains) { publisher?.publish(events) }
    return events
  }

  nonisolated static func overtakes(
    _ newer: CareEvent.Kind, pending: CareEvent.Kind, amountOwner: UUID?
  ) -> Bool {
    switch (pending, newer) {
    case (.pumpAmount, .correction(let id, _, _)): id == amountOwner
    case (.nursingStart, .nursingStart), (.pumpStart, .pumpStart): true
    case (.nursingSwitch(let id, _), .nursingSwitch(let other, _)),
      (.nursingSwitch(let id, _), .nursingStop(let other)),
      (.nursingStop(let id), .nursingSwitch(let other, _)),
      (.nursingStop(let id), .nursingStop(let other)),
      (.pumpStop(let id), .pumpStop(let other)),
      (.pumpAmount(let id, _), .pumpAmount(let other, _)),
      (.correction(let id, _, _), .correction(let other, _, _)),
      (.nursingSwitch(let id, _), .correction(let other, _, _)),
      (.nursingStop(let id), .correction(let other, _, _)),
      (.pumpStop(let id), .correction(let other, _, _)):
      id == other
    default: false
    }
  }

  func commit(
    _ event: CareEvent, expecting entry: Entry?, journal: Journal, publisher: SnapshotPublisher
  ) async -> CommitResult {
    #if DEBUG && targetEnvironment(simulator)
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return .notConfirmed
      }
    #endif
    return await CareLog.commit(event, expecting: entry, journal: journal, publisher: publisher)
  }
}
