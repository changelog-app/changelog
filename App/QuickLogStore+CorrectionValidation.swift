import Core
import Foundation

extension QuickLogStore {
  func validation(
    for id: UUID, replacement: Entry?, replacingNursingSplit: Bool = false
  ) -> String? {
    CorrectionValidator.validate(
      entryID: id, replacement: replacement, timeline: timeline, now: Date(),
      replacingNursingSplit: replacingNursingSplit
    ).map(Self.message)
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

  func correct(
    _ id: UUID, replacement: Entry?, expecting value: Entry? = nil, eventID: UUID = UUID(),
    replacingNursingSplit: Bool = false, offersUndo: Bool = false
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
      removalSequence += 1
      pendingRemovals[eventID] = .init(
        entry: TimelineEntry(id: id, value: original), sequence: removalSequence)
      removalScopes[eventID] = removalScope
    }
    expectedEntries[eventID] = value
    let observed = correctionObservations(
      for: id, replacement: replacement, replacingNursingSplit: replacingNursingSplit)
    return await save(
      CareEvent(
        id: eventID, kind: .correction(entryID: id, replacement: replacement, observed: observed)))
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
