import Core
import Foundation

extension QuickLogStore {
  func validation(
    for id: UUID, replacement: Entry?, replacingNursingSplit: Bool = false
  ) -> String? {
    CorrectionValidator.validate(
      entryID: id, replacement: replacement, timeline: timeline, now: Date(),
      replacingNursingSplit: replacingNursingSplit
    ).map { Self.message(for: $0) }
  }

  func correctionObservations(
    for id: UUID, replacement: Entry?, replacingNursingSplit: Bool
  ) -> [UUID] {
    let current = entries.first { $0.id == id }?.value
    let omitSwitches: Bool
    switch (current, replacement) {
    case (.nursing(_, _, let previous), .nursing(_, .some, let side)):
      omitSwitches = replacingNursingSplit && previous == side
    default:
      omitSwitches = false
    }
    return Timeline.observedIDs(for: id, in: events, replacingNursingSplit: omitSwitches)
  }

  func failedNursingCorrection(_ event: CareEvent) -> TimelineEntry? {
    guard case .correction(let id, .nursing, let observed) = event.kind else { return nil }
    let seen = Set(observed)
    let history = events.filter { $0.id == id || seen.contains($0.id) }
    return Timeline(events: history + [event]).entries.first { $0.id == id }
  }

  /// `takingBack`: the edit this correction reverses. A nursing correction that has seen it can't bring a replaced
  /// split back, so it leaves that one out. Its later time still makes it win.
  func correct(
    _ id: UUID, replacement: Entry?, expecting value: Entry? = nil, eventID: UUID = UUID(),
    replacingNursingSplit: Bool = false, offersUndo: Bool = false, takingBack edit: UUID? = nil
  ) async -> Bool {
    guard phase == .ready, !failures.contains(where: { $0.id == eventID }),
      value != nil
        || validation(
          for: id, replacement: replacement, replacingNursingSplit: replacingNursingSplit
        ) == nil
    else {
      return false
    }
    if replacement == nil || offersUndo {
      guard let original = value ?? entries.first(where: { $0.id == id })?.value else {
        return false
      }
      prepareUndo(of: eventID, on: TimelineEntry(id: id, value: original), edited: replacement)
    }
    expectedEntries[eventID] = value
    var observed = correctionObservations(
      for: id, replacement: replacement, replacingNursingSplit: replacingNursingSplit)
    if case .nursing = replacement { observed.removeAll { $0 == edit } }
    return await save(
      CareEvent(
        id: eventID, kind: .correction(entryID: id, replacement: replacement, observed: observed)))
  }

  private func prepareUndo(of eventID: UUID, on entry: TimelineEntry, edited: Entry?) {
    removalSequence += 1
    pendingRemovals[eventID] = .init(
      entry: entry, edited: edited, seen: Set(Timeline.observedIDs(for: entry.id, in: events)),
      sequence: removalSequence)
    removalScopes[eventID] = removalScope
  }

  /// Saves only another amount, with Undo. An unchanged one writes nothing.
  func changeAmount(of entry: TimelineEntry, to amount: Volume) async -> Bool {
    let replacement = entry.value.replacingAmount(amount)
    guard canChangeAmount(entry), replacement != entry.value else { return false }
    return await correct(
      entry.id, replacement: replacement, expecting: entry.value, offersUndo: true)
  }

  /// One step up or down, for the actions of VoiceOver and Switch Control. Nil where none is possible.
  func amountStep(_ steps: Int, of entry: TimelineEntry, in unit: VolumeUnit) -> Volume? {
    guard canChangeAmount(entry), let amount = entry.value.recordedAmount else { return nil }
    let next = AmountStep.from(amount, in: unit, steps: steps).volume
    return next == amount ? nil : next
  }
}

/// The edit drawer.
extension QuickLogStore {
  /// Why this draft can't be saved, and where to correct it. Nil without a change.
  func issue(in draft: EntryDraft) -> EntryDraft.Issue? {
    if let issue = draft.issue { return issue }
    let now = Date()
    guard draft.isChanged,
      let error = CorrectionValidator.validate(
        entryID: draft.original.id, replacement: draft.replacement, timeline: timeline, now: now,
        replacingNursingSplit: draft.replacesNursingSplit)
    else { return nil }
    return .init(
      place: draft.place(of: error, now: now),
      reason: Self.message(for: error, pumpLength: draft.pumpLength))
  }

  /// Saves the draft as one change, with Undo. Nothing changed: nothing is written. Needs a store that isn't busy.
  func save(_ draft: EntryDraft, addingAmountTo stopID: UUID?) async {
    let entry = draft.original
    // Another phone's change wins, whatever this draft holds: the journal refuses it with the usual message.
    let isCurrent = entries.first { $0.id == entry.id }?.value == entry.value
    if let reason = draft.issue?.reason ?? (isCurrent ? issue(in: draft)?.reason : nil) {
      refuse(reason)
      return
    }
    guard draft.isChanged else { return }
    let replacement = draft.replacement
    // Its own event: a partner's new time from the same moment stays.
    if isCurrent, let stopID, let amount = entry.value.amountAdded(by: replacement) {
      let event = CareEvent(kind: .pumpAmount(stopID: stopID, amount: amount), by: author)
      prepareUndo(of: event.id, on: entry, edited: replacement)
      if phase == .ready { _ = await save(event) } else { keepForRetry(event) }
    } else {
      await change(entry, to: replacement, replacingNursingSplit: draft.replacesNursingSplit)
    }
  }

  /// Nil removes the entry. A journal that can't be read keeps the change for Retry, which offers Undo as well.
  func change(
    _ entry: TimelineEntry, to replacement: Entry?, replacingNursingSplit: Bool = false
  ) async {
    guard phase == .unavailable else {
      _ = await correct(
        entry.id, replacement: replacement, expecting: entry.value,
        replacingNursingSplit: replacingNursingSplit, offersUndo: true)
      return
    }
    let observed = correctionObservations(
      for: entry.id, replacement: replacement, replacingNursingSplit: replacingNursingSplit)
    let event = CareEvent(
      kind: .correction(entryID: entry.id, replacement: replacement, observed: observed),
      by: author)
    prepareUndo(of: event.id, on: entry, edited: replacement)
    expectedEntries[event.id] = entry.value
    keepForRetry(event)
  }
}

extension Entry {
  /// Set if the edit only adds the amount an old pump was saved without.
  fileprivate func amountAdded(by edit: Entry) -> Volume? {
    guard case .pump(let end, nil, let duration) = self,
      case .pump(end, let amount?, duration) = edit
    else { return nil }
    return amount
  }
}

extension SessionTimeValidation {
  @MainActor
  func logSheetMessage(pumpLength: TimeInterval? = nil) -> String {
    switch error {
    case .overlapsNursing:
      guard let conflictingEnd else { return "A feed is already running." }
      return "Earlier overlaps the feed that ended \(clock(conflictingEnd))."
    case .overlapsPump:
      guard let conflictingStart else { return QuickLogStore.message(for: error) }
      return "Overlaps the pump that started \(clock(conflictingStart))."
    default: return QuickLogStore.message(for: error, pumpLength: pumpLength)
    }
  }

  private func clock(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }
}
