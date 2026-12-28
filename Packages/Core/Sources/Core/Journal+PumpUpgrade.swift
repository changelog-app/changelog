import Foundation

extension Journal {
  /// Older versions timed pumps. Any that still runs in this journal becomes a finished entry at
  /// its shown start. Practice sharing merges a partner's running timers: those aren't ours.
  public func finishOpenPumps() throws {
    guard !pumpsFinished, !isolatedPractice else { return }
    // An erased journal must not come back.
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    let finished = finishedPumps(in: history)
    if !finished.events.isEmpty {
      try prepareFile()
      try write(finished.events, after: bytes, at: history.offset)
      checkpoint(finished)
    }
    pumpsFinished = true
  }

  /// One event for each visible running pump. The originals stay.
  func finishedPumps(in history: Replay) -> Stamped {
    let open = Timeline(events: history.events, now: now()).openSessions
      .filter { $0.kind == .pumping }
    let events = open.map { pump -> CareEvent in
      let finished = CareEvent(
        date: now(),
        kind: .correction(
          entryID: pump.id, replacement: .pump(end: pump.start, amount: nil, duration: nil),
          observed: Timeline.observedIDs(for: pump.id, in: history.events)), by: pump.by)
      // A long edit history doesn't fit in a correction.
      return Self.fitsOneLine(finished)
        ? finished : CareEvent(date: pump.start, kind: .pumpStop(startID: pump.id), by: pump.by)
    }
    return stamp(events, history: history)
  }

  static func fitsOneLine(_ event: CareEvent) -> Bool {
    // Its clock is set on writing and can take a few more digits.
    ((try? line(for: event))?.count).map { $0 <= maximumLineBytes - 16 } ?? false
  }
}
