import Foundation

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, unknownEntry
}

public enum CorrectionValidator {
  public static func validate(
    entryID: UUID, replacement: Entry?, events: [CareEvent], now: Date
  ) -> CorrectionError? {
    let timeline = Timeline(events: events)
    guard timeline.knowsEntry(entryID) else { return .unknownEntry }
    guard let replacement else { return nil }
    func isFuture(_ date: Date) -> Bool {
      // The editor's picker has minute precision.
      floor(date.timeIntervalSinceReferenceDate / 60)
        > floor(now.timeIntervalSinceReferenceDate / 60)
    }
    if case .nursing(let start, let end, _) = replacement {
      if let end, end < start { return .endBeforeStart }
      if isFuture(start) || end.map(isFuture) == true { return .inFuture }
      if end == start { return nil }
      for entry in timeline.entries where entry.id != entryID {
        guard case .nursing(let otherStart, let otherEnd, _) = entry.value,
          otherStart != otherEnd
        else { continue }
        if let otherEnd, otherEnd <= start { continue }
        if let end, end <= otherStart { continue }
        return .overlapsNursing
      }
    } else if isFuture(replacement.date) {
      return .inFuture
    }
    return nil
  }
}
