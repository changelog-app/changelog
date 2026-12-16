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
    // A later reload failure must not turn a verified restore into a failed write.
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
