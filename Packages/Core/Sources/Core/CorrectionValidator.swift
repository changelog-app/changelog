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
    case .pumpStart:
      return backdateOverlap(.pumping(start: event.date), for: event, timeline: timeline)
    case .pump(let amount, let duration):
      return backdateOverlap(
        .pump(end: event.date, amount: amount, duration: duration), for: event,
        timeline: timeline, point: duration == nil)
    case .nursingStop(let id), .pumpStop(let id):
      // Stale or wrong-kind stops keep the journal's existing transition outcome.
      guard let session = timeline.session(id), session.end == nil else { return nil }
      switch (event.kind, session.kind) {
      case (.nursingStop, .nursing), (.pumpStop, .pumping): break
      default: return nil
      }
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
    for entry in timeline.entries where entry.id != event.id {
      guard let other = interval(entry.value), span.conflict == other.conflict,
        point ? other.contains(event.date) : span.overlaps(other)
      else { continue }
      return BackdateRejection(error: span.conflict, boundary: other.end ?? other.start)
    }
    return nil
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
