import Foundation

/// What to write when lines arrive from the shared log.
struct Arrival {
  var ready: [String]
  /// Keeps timers running here.
  var kept: [CareEvent] = []
}

extension Journal {
  /// Only finished entries are shared, so a timer runs only on the phone that has it. Lines that
  /// say otherwise wait in the checkpoint: after a conflict or a lost line they would show a feed
  /// that nobody can stop.
  func arrival(
    _ lines: [String], state: inout ScopedSyncState, author: UUID
  ) throws -> Arrival {
    let lines = (state.held ?? []) + lines
    guard !lines.isEmpty else { return Arrival(ready: []) }
    let local = try Self.replay(verifiedJournalBytes()).events
    let onDisk = Set(local.map(\.id))
    let arriving = lines.compactMap { try? Self.classify(Data($0.utf8)).events?.first }
    // Our own upload coming back.
    guard !onDisk.isSuperset(of: arriving.map(\.id)) else { return Arrival(ready: lines) }
    let shared = state.confirmed.union(arriving.map(\.id))
    let histories = Timeline.index(local + arriving).histories
    let unfinished = Timeline(events: local + arriving, now: now()).openSessions
      .compactMap { histories[$0.id]?.all.map(\.id) }.filter { shared.isSuperset(of: $0) }
    var waiting = Set(unfinished.joined()).subtracting(onDisk)
    let after = local + arriving.filter { !waiting.contains($0.id) }
    var kept: [CareEvent] = []
    let timers = Timeline(events: local, now: now())
      .keepingTimers(after: after, now: now(), author: author)
    for (entry, events) in timers {
      if events.allSatisfy(Self.fitsOneLine) {
        kept += events
      } else {
        // Too long a session to correct. What arrived for it waits until the timer stops here.
        waiting.formUnion(Set(histories[entry]?.all.map(\.id) ?? []).subtracting(onDisk))
      }
    }
    let held = lines.filter { Self.remoteID($0).map(waiting.contains) == true }
    state.held = held.isEmpty ? nil : held
    return Arrival(
      ready: lines.filter { Self.remoteID($0).map(waiting.contains) != true }, kept: kept)
  }

  private static func fitsOneLine(_ event: CareEvent) -> Bool {
    // Its clock is set on writing and can take a few more digits.
    ((try? line(for: event))?.count).map { $0 <= maximumLineBytes - 16 } ?? false
  }
}

extension Timeline {
  /// A partner can delete or edit an entry this phone has reopened. Its timer keeps running here:
  /// what to write for each such entry.
  fileprivate func keepingTimers(
    after events: [CareEvent], now: Date, author: UUID
  ) -> [UUID: [CareEvent]] {
    guard !openSessions.isEmpty else { return [:] }
    let merged = Timeline(events: events, now: now)
    return openSessions.reduce(into: [:]) { kept, session in
      guard let value = correctionTarget(session.id)?.value,
        let target = merged.correctionTarget(session.id), target.hidden || !target.value.isRunning
      else { return }
      if target.hidden {
        kept[session.id] = continuing(session, author: author)
      } else {
        let seen = Timeline.observedIDs(for: session.id, in: events)
        let reopened = CareEvent.Kind.correction(
          entryID: session.id, replacement: value, observed: seen)
        kept[session.id] = [CareEvent(date: now, kind: reopened, by: author)]
      }
    }
  }

  /// The deletion stays (#279). What still runs becomes an entry of its own.
  private func continuing(_ session: Session, author: UUID) -> [CareEvent] {
    guard session.kind == .nursing else {
      return [CareEvent(date: session.start, kind: .pumpStart, by: author)]
    }
    let start = CareEvent(
      date: session.start, kind: .nursingStart(side: startSide(for: session.id)), by: author)
    return [start]
      + nursingSwitches(for: session.id).compactMap { event -> CareEvent? in
        guard case .nursingSwitch(_, let side) = event.kind else { return nil }
        return CareEvent(
          date: event.date, kind: .nursingSwitch(startID: start.id, side: side), by: author)
      }
  }
}
