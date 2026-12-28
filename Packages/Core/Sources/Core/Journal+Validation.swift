import Foundation

extension Journal {
  /// Throws for invalid writes; returns an outcome when the write must not happen.
  func validate(
    _ event: CareEvent, expecting value: Entry?, events: [CareEvent]
  ) throws -> AppendOutcome? {
    lazy var instant = now()
    lazy var timeline = Timeline(events: events, now: instant)
    lazy var currentTime = CareEvent.roundedDate(instant)
    switch event.kind {
    case .growth(let measurement):
      guard measurement.isValid else { throw JournalError.invalidGrowth }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .note(let text):
      guard NoteText.normalized(text) == text else { throw JournalError.invalidNote }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .correction(let id, let replacement, let observed):
      if let value, timeline.entries.first(where: { $0.id == id })?.value != value {
        throw JournalError.invalidCorrection(.entryChanged)
      }
      let seen = Set(observed)
      let switches = timeline.nursingSwitches(for: id)
      let error = CorrectionValidator.validate(
        entryID: id, replacement: replacement, timeline: timeline, now: currentTime,
        replacingNursingSplit: !seen.isEmpty && switches.allSatisfy { !seen.contains($0.id) })
      if let error { throw JournalError.invalidCorrection(error) }
    case .nursingStart:
      _ = try timeline.transition(event.kind)
      try validateNewStart(event, timeline: timeline, now: currentTime)
    case .nursingStop:
      if let outcome = try timeline.transition(event.kind) { return outcome }
      try Self.validateSessionTime(event, timeline: timeline, now: instant)
    case .pumpStart, .pumpStop:
      // Older versions timed pumps. Their events are only read now.
      throw JournalError.invalidPumpTransition
    case .nursingSwitch:
      return try timeline.transition(event.kind)
    case .pumpAmount(let target, let amount):
      guard timeline.acceptsPumpAmount(target: target), amount.value > 0 else {
        throw JournalError.invalidPumpTransition
      }
    case .pump(let amount, let duration):
      if let amount, amount.value <= 0 { throw JournalError.invalidPumpTransition }
      let error = CorrectionValidator.validateTimes(
        .pump(end: event.date, amount: amount, duration: duration),
        excluding: event.id, timeline: timeline, now: currentTime)
      if let error { throw JournalError.invalidCorrection(error) }
    case .stopUndone(let id):
      guard let open = timeline.undoReplacement(stopID: id), case .nursing = open.value,
        CorrectionValidator.validate(
          entryID: open.id, replacement: open.value, timeline: timeline, now: currentTime) == nil
      else { throw JournalError.invalidStopUndo }
    default: break
    }
    return nil
  }

  private func validateNewStart(_ event: CareEvent, timeline: Timeline, now: Date) throws {
    let error = CorrectionValidator.validateTimes(
      Timeline.rootValue(event), excluding: event.id, timeline: timeline, now: now)
    if let error { throw JournalError.invalidCorrection(error) }
  }
}
