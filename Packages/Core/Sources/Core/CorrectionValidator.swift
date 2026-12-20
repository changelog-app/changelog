import Foundation

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, overlapsPump, unknownEntry, entryChanged
  case kindMismatch, invalidGrowth, invalidNote
}

public struct SessionTimeValidation: Equatable, Sendable {
  public let error: CorrectionError
  public let conflictingEnd: Date?

  init(_ error: CorrectionError, conflictingEnd: Date? = nil) {
    self.error = error
    self.conflictingEnd = conflictingEnd
  }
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
    timeIssue(value, excluding: id, timeline: timeline, now: now)?.error
  }

  /// A log control may sweep a closed session through a later end to catch crossed sessions.
  public static func logSessionIssue(
    _ value: Entry, through: Date? = nil, timeline: Timeline, now: Date
  ) -> SessionTimeValidation? {
    // Keep the existing nursing-start invariant even for a finished feed.
    if case .nursing = value, timeline.openSessions.contains(where: { $0.kind == .nursing }) {
      return SessionTimeValidation(.overlapsNursing)
    }
    return timeIssue(value, through: through, includesInstant: true, timeline: timeline, now: now)
  }

  private static func timeIssue(
    _ value: Entry, excluding id: UUID? = nil, through: Date? = nil,
    includesInstant: Bool = false, timeline: Timeline, now: Date
  ) -> SessionTimeValidation? {
    if value.date > now { return SessionTimeValidation(.inFuture) }
    guard var span = interval(value) else { return nil }
    if let end = span.end {
      if end < span.start { return SessionTimeValidation(.endBeforeStart) }
      if end > now { return SessionTimeValidation(.inFuture) }
      if let through {
        span = SessionInterval(conflict: span.conflict, start: span.start, end: max(through, end))
      }
    }
    return
      timeline.entries.lazy.filter { $0.id != id }
      .compactMap { interval($0.value) }.filter { other in
        if includesInstant, span.start == span.end, span.conflict == other.conflict {
          return other.start <= span.start && (other.end.map { span.start < $0 } ?? true)
        }
        return span.overlaps(other)
      }
      .max(by: { ($0.end ?? .distantFuture) < ($1.end ?? .distantFuture) })
      .map { SessionTimeValidation(span.conflict, conflictingEnd: $0.end) }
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
