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
    if case .nursing(let start, let end, _) = replacement {
      if let end, end < start { return .endBeforeStart }
      if start > now { return .inFuture }
      if let end, end > now { return .inFuture }
      if end == start { return nil }
      for entry in timeline.entries where entry.id != entryID {
        guard case .nursing(let otherStart, let otherEnd, _) = entry.value,
          otherStart != otherEnd
        else { continue }
        if let otherEnd, otherEnd <= start { continue }
        if let end, end <= otherStart { continue }
        return .overlapsNursing
      }
    } else if replacement.date > now {
      return .inFuture
    }
    return nil
  }
}
