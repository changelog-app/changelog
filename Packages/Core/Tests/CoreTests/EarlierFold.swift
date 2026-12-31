import Foundation

@testable import Core

/// The fold as it was before replay had an end (2026-12), kept to compare: journals that opened
/// then must show the same now.
enum EarlierFold {
  typealias History = Timeline.History
  typealias Record = Timeline.Record

  /// What a correction's author had seen. Legacy corrections (no `observed`) saw every
  /// earlier event of the entry, so single-phone histories keep their order. They always saw an
  /// imported feed's stop: it came with the feed, whatever clock another phone imported it with.
  private static func observed(by correction: CareEvent, in history: History) -> Set<UUID> {
    guard case .correction(_, _, let observed) = correction.kind else { return [] }
    if !observed.isEmpty { return Set(observed) }
    return Set(
      history.all.filter { HuckleberryID.isImport($0.id) || Timeline.precedes($0, correction) }.map(
        \.id))
  }

  /// Projections of observed subsets repeat across deletes and undos; one fold per subset.
  final class Memo {
    var records: [Set<UUID>: Record] = [:]
  }

  static func project(_ history: History, nowMs: Int64?, memo: Memo = Memo()) -> Record {
    let key = Set(history.all.map(\.id))
    if let cached = memo.records[key] { return cached }
    let record = fold(history, nowMs: nowMs, memo: memo)
    memo.records[key] = record
    return record
  }

  private static func fold(_ history: History, nowMs: Int64?, memo: Memo) -> Record {
    let corrections = history.corrections
    let candidates = corrections.filter { correction in
      !corrections.contains { observed(by: $0, in: history).contains(correction.id) }
    }
    let winner = candidates.filter { correction in
      nowMs.map { !HybridClock.isQuarantined(correction.hlc, nowMs: $0) } ?? true
    }.max(by: Timeline.precedes)

    func before(_ correction: CareEvent) -> Record {
      project(history.keeping(observed(by: correction, in: history)), nowMs: nowMs, memo: memo)
    }
    if let delete = liveDelete(in: history, before: before) {
      // Keeps the removed value and switch history: Undo restores exactly this.
      var record = before(delete)
      record.hidden = true
      return record
    }
    guard let winner, let value = Timeline.replacement(winner) else {
      return Timeline.raw(history, unobserved: nil)
    }
    let seen = observed(by: winner, in: history)
    var record = Timeline.raw(
      history.keeping(Set(history.raw.map(\.id)).subtracting(seen)), unobserved: value)
    lazy var previous = before(winner)
    if case .nursing = value {
      applyNursingCorrection(value, to: &record, previous: previous)
    }
    if case .pump(let end, _, let duration) = value {
      if history.root.kind == .pumpStart, record.stopID == nil { record.stopID = previous.stopID }
      let target = record.stopID ?? history.root.id
      let added = history.amounts.filter { event in
        guard !seen.contains(event.id), case .pumpAmount(let id, _) = event.kind else {
          return false
        }
        return id == target
      }.max(by: Timeline.precedes)
      if case .pumpAmount(_, let amount) = added?.kind {
        record.value = .pump(end: end, amount: amount, duration: duration)
      }
    }
    if record.endedBy == nil, value.isClosedSession { record.endedBy = winner.by }
    return record
  }

  private static func applyNursingCorrection(
    _ replacement: Entry, to record: inout Record, previous: Record
  ) {
    guard case .nursing(_, let replacementEnd, let side) = replacement,
      case .nursing(let start, let end, _) = record.value
    else { return }
    let inherited: [NursingStretch]
    if case .nursing(_, _, side) = previous.value {
      record.startSide = previous.startSide
      record.switches = orderedSwitches(previous.switches + record.switches)
      inherited = previous.nursingStretches
    } else {
      record.startSide = side
      inherited = []
    }
    guard let end else { return }
    if replacementEnd != nil, !inherited.isEmpty {
      record.nursingStretches = NursingSplit.adjust(inherited, start: start, end: end)
    } else {
      record.nursingStretches = NursingSplit.replay(
        start: start, end: end, side: record.startSide, switches: record.switches)
    }
  }

  /// #279 choice A: a delete stays unless an Undo that saw it restores exactly what it removed.
  /// Concurrent or later ordinary edits never revive it.
  private static func liveDelete(
    in history: History, before: (CareEvent) -> Record
  ) -> CareEvent? {
    history.corrections.filter { Timeline.replacement($0) == nil }.filter { delete in
      // Another phone can hold the same weight in an older build's unit.
      let removed = before(delete).value.canonicalizingGrowth
      return !history.corrections.contains { undo in
        guard let restored = Timeline.replacement(undo)?.canonicalizingGrowth else { return false }
        return observed(by: undo, in: history).contains(delete.id)
          && (restored == removed || restored == CareEvent.roundedEntry(removed))
      }
    }.max(by: Timeline.precedes)
  }

  private static func orderedSwitches(_ switches: [CareEvent]) -> [CareEvent] {
    switches.sorted { $0.date != $1.date ? $0.date < $1.date : Timeline.precedes($0, $1) }
  }
}
