import Foundation

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, overlapsPump, unknownEntry, entryChanged
}

public enum CorrectionValidator {
  private struct SessionInterval {
    let conflict: CorrectionError
    let start: Date
    let end: Date?

    func overlaps(_ other: Self) -> Bool {
      guard conflict == other.conflict, start != end, other.start != other.end else { return false }
      if let end, end <= other.start { return false }
      if let otherEnd = other.end, otherEnd <= start { return false }
      return true
    }
  }

  public static func validate(
    entryID: UUID, replacement: Entry?, events: [CareEvent], now: Date
  ) -> CorrectionError? {
    validate(
      entryID: entryID, replacement: replacement, timeline: Timeline(events: events), now: now)
  }

  static func validate(
    entryID: UUID, replacement: Entry?, timeline: Timeline, now: Date
  ) -> CorrectionError? {
    guard timeline.knowsEntry(entryID) else { return .unknownEntry }
    guard let replacement else { return nil }
    return validateTimes(replacement, excluding: entryID, timeline: timeline, now: now)
  }

  public static func validateTimes(
    _ value: Entry, excluding id: UUID, timeline: Timeline, now: Date
  ) -> CorrectionError? {
    if value.date > now { return .inFuture }
    guard let span = interval(value) else { return nil }
    if let end = span.end, end < span.start { return .endBeforeStart }
    if let end = span.end, end > now { return .inFuture }
    for entry in timeline.entries where entry.id != id {
      if let other = interval(entry.value), span.overlaps(other) { return span.conflict }
    }
    return nil
  }

  private static func interval(_ value: Entry) -> SessionInterval? {
    switch value {
    case .nursing(let start, let end, _):
      SessionInterval(conflict: .overlapsNursing, start: start, end: end)
    case .pumping(let start):
      SessionInterval(conflict: .overlapsPump, start: start, end: nil)
    case .pump(let end, _, _):
      SessionInterval(conflict: .overlapsPump, start: value.date, end: end)
    default: nil
    }
  }
}
