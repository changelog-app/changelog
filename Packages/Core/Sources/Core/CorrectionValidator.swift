import Foundation

extension Journal {
  static func validateSessionTime(_ event: CareEvent, timeline: Timeline, now: Date) throws {
    let rejection = CorrectionValidator.shortcutError(
      for: event, timeline: timeline, now: now, requiresElapsedTime: false)
    if let rejection { throw JournalError.invalidCorrection(rejection.error) }
  }
}

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, overlapsPump, unknownEntry, entryChanged
  case kindMismatch, invalidGrowth, invalidNote
  case nursingSplitStart, nursingSplitEnd
}

public struct SessionTimeValidation: Equatable, Sendable {
  public let error: CorrectionError
  public let conflictingStart: Date?
  public let conflictingEnd: Date?

  init(
    _ error: CorrectionError, conflictingStart: Date? = nil, conflictingEnd: Date? = nil
  ) {
    self.error = error
    self.conflictingStart = conflictingStart
    self.conflictingEnd = conflictingEnd
  }
}

public enum CorrectionValidator {
  public struct BackdateRejection: Sendable {
    public let error: CorrectionError
    public let boundary: Date?
  }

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

    func contains(_ date: Date) -> Bool {
      start <= date && (end.map { date < $0 } ?? true)
    }
  }

  public static func shortcutError(
    for event: CareEvent, timeline: Timeline, now: Date, requiresElapsedTime: Bool = true
  ) -> BackdateRejection? {
    if event.date > CareEvent.roundedDate(now) {
      return BackdateRejection(error: .inFuture, boundary: nil)
    }
    switch event.kind {
    case .nursingStart(let side):
      return backdateOverlap(
        .nursing(start: event.date, end: nil, side: side), for: event, timeline: timeline)
    case .pump(let amount, let duration):
      return backdateOverlap(
        .pump(end: event.date, amount: amount, duration: duration), for: event,
        timeline: timeline, point: duration == nil)
    case .nursingStop(let id):
      // Stale or wrong-kind stops keep the journal's existing transition outcome.
      guard let session = timeline.session(id), session.end == nil, session.kind == .nursing
      else { return nil }
      // A concurrent correction can move the start after an ordinary stop's timestamp.
      // Keep the existing clamp for that race. Radial choices use the visible start.
      let start =
        requiresElapsedTime
        ? session.start : min(session.start, timeline.recordedStart(for: id) ?? session.start)
      let boundary = max(start, timeline.nursingSwitches(for: id).last?.date ?? start)
      if event.date < boundary || (requiresElapsedTime && event.date == boundary) {
        return BackdateRejection(error: .endBeforeStart, boundary: boundary)
      }
      return nil
    default:
      return nil
    }
  }

  private static func backdateOverlap(
    _ value: Entry, for event: CareEvent, timeline: Timeline, point: Bool = false
  ) -> BackdateRejection? {
    guard let span = interval(value) else { return nil }
    if let end = span.end, end < span.start {
      return BackdateRejection(error: .endBeforeStart, boundary: span.start)
    }
    for entry in timeline.entries(reaching: span.start) where entry.id != event.id {
      guard let other = interval(entry.value), span.conflict == other.conflict,
        point ? other.contains(event.date) : span.overlaps(other)
      else { continue }
      // A pump is known by its start, a feed by its end.
      let end = span.conflict == .overlapsPump ? nil : other.end
      return BackdateRejection(error: span.conflict, boundary: end ?? other.start)
    }
    return nil
  }

  public static func validate(
    entryID: UUID, replacement: Entry?, events: [CareEvent], now: Date,
    replacingNursingSplit: Bool = false
  ) -> CorrectionError? {
    validate(
      entryID: entryID, replacement: replacement, timeline: Timeline(events: events), now: now,
      replacingNursingSplit: replacingNursingSplit)
  }

  public static func validate(
    entryID: UUID, replacement: Entry?, timeline: Timeline, now: Date,
    replacingNursingSplit: Bool = false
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
    if let error = replacementIssue(replacement, replacing: target.value) { return error }
    if let error = validateTimes(replacement, excluding: entryID, timeline: timeline, now: now) {
      return error
    }
    if let split = timeline.nursingSplit(for: entryID), !replacingNursingSplit {
      switch (target.value, replacement) {
      case (.nursing(_, _, let previous), .nursing(let start, let end?, let side))
      where previous == side:
        if !split.acceptsStart(start) { return .nursingSplitStart }
        if !split.acceptsEnd(end) { return .nursingSplitEnd }
      default: break
      }
    }
    return target.hidden && !restores ? .unknownEntry : nil
  }

  static func replacementIssue(
    _ replacement: Entry, replacing target: Entry, restoring: Bool = false
  ) -> CorrectionError? {
    switch (target, replacement) {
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
    return nil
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
      timeline.entries(reaching: span.start).lazy.filter { $0.id != id }
      .compactMap { interval($0.value) }.filter { other in
        if includesInstant, span.start == span.end, span.conflict == other.conflict {
          return other.start <= span.start && (other.end.map { span.start < $0 } ?? true)
        }
        return span.overlaps(other)
      }
      .max(by: { ($0.end ?? .distantFuture) < ($1.end ?? .distantFuture) })
      .map {
        SessionTimeValidation(
          span.conflict, conflictingStart: $0.start, conflictingEnd: $0.end)
      }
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
