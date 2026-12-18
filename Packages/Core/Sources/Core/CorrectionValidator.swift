import Foundation

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, overlapsPump, unknownEntry, entryChanged
  case kindMismatch, invalidGrowth, invalidNote
}

public enum CorrectionValidator {
  struct SessionInterval {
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
    entryID: UUID, replacement: Entry?, timeline: Timeline, now: Date, restoring: Bool = false
  ) -> CorrectionError? {
    guard let target = timeline.correctionTarget(entryID) else { return .unknownEntry }
    let restores =
      replacement == target.value || replacement == CareEvent.roundedEntry(target.value)
    // #279 choice A: a deleted entry comes back only through Undo, never an ordinary edit.
    if target.hidden {
      switch target.value {
      case .growth, .note: guard restores else { return .unknownEntry }
      default: guard replacement != nil else { return .unknownEntry }
      }
    }
    guard let replacement else { return nil }
    switch (target.value, replacement) {
    case (.growth(_, let original), .growth(_, let measurement)):
      guard restoring ? measurement.isValidForRestore : measurement.isValid(preserving: original)
      else {
        return .invalidGrowth
      }
    case (.note, .note(_, let text)):
      guard NoteText.normalized(text) != nil else { return .invalidNote }
    case (.growth, _), (.note, _), (_, .growth), (_, .note):
      return .kindMismatch
    default: break
    }
    if let error = validateTimes(replacement, excluding: entryID, timeline: timeline, now: now) {
      return error
    }
    return target.hidden && !restores ? .unknownEntry : nil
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

  static func interval(_ value: Entry) -> SessionInterval? {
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
