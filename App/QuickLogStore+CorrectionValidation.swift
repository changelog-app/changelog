import Core
import Foundation

extension QuickLogStore {
  func validation(
    for id: UUID, replacement: Entry?, replacingNursingSplit: Bool = false
  ) -> String? {
    CorrectionValidator.validate(
      entryID: id, replacement: replacement, events: events, now: Date(),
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
}
