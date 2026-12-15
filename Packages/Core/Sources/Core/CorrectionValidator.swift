import Foundation

public enum CorrectionError: Error, Equatable, Sendable {
  case endBeforeStart, inFuture, overlapsNursing, unknownEntry
  case kindMismatch, invalidGrowth, invalidNote
}

public enum CorrectionValidator {
  public static func validate(
    entryID: UUID, replacement: Entry?, events: [CareEvent], now: Date
  ) -> CorrectionError? {
    let timeline = Timeline(events: events)
    guard let target = timeline.correctionTarget(entryID) else { return .unknownEntry }
    if target.hidden {
      switch target.value {
      case .growth, .note:
        guard replacement == target.value else { return .unknownEntry }
      default: break
      }
    }
    guard let replacement else { return nil }
    switch (target.value, replacement) {
    case (.growth, .growth(_, let measurement)):
      guard measurement.isValid else { return .invalidGrowth }
    case (.note, .note(_, let text)):
      guard NoteText.normalized(text) != nil else { return .invalidNote }
    case (.growth, _), (.note, _), (_, .growth), (_, .note):
      return .kindMismatch
    default: break
    }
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
