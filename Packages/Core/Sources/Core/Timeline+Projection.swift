import Foundation

/// Per-entry fold for `Timeline` (sync-design §3.3).
extension Timeline {
  /// Everything one entry's projection reads: its root, raw follow-ups and corrections.
  struct History {
    let root: CareEvent
    var stops: [CareEvent] = []
    var switches: [CareEvent] = []
    var amounts: [CareEvent] = []
    var undos: [CareEvent] = []
    var corrections: [CareEvent] = []

    var raw: [CareEvent] { [root] + stops + switches + amounts + undos }
    var all: [CareEvent] { raw + corrections }

    func keeping(_ ids: Set<UUID>) -> History {
      var kept = History(root: root)
      kept.stops = stops.filter { ids.contains($0.id) }
      kept.switches = switches.filter { ids.contains($0.id) }
      kept.amounts = amounts.filter { ids.contains($0.id) }
      kept.undos = undos.filter { ids.contains($0.id) }
      kept.corrections = corrections.filter { ids.contains($0.id) }
      return kept
    }
  }

  struct Record: Sendable {
    let root: CareEvent
    var value: Entry
    var hidden = false
    var startSide: Side?
    var switches: [CareEvent] = []
    var nursingStretches: [NursingStretch] = []
    /// Stop that set the end; pump amounts and Undo stop target it.
    var stopID: UUID?
    /// Open value an Undo stop restores.
    var beforeStop: Entry?
    var endedBy: UUID?
    var clamped = false
  }

  /// Groups follow-ups under their root. Returns how many wait for a missing target.
  static func index(_ events: [CareEvent]) -> (histories: [UUID: History], held: Int) {
    var held = 0
    var byID: [UUID: CareEvent] = [:]
    for event in events where byID[event.id] == nil { byID[event.id] = event }
    var histories: [UUID: History] = [:]
    for event in byID.values where Self.isRoot(event.kind) {
      histories[event.id] = History(root: event)
    }
    var stopTargets: [UUID: UUID] = [:]
    for event in byID.values {
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id):
        stopTargets[event.id] = id
      default: break
      }
    }
    for event in byID.values {
      let target: UUID
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id), .nursingSwitch(let id, _),
        .correction(let id, _, _):
        target = id
      case .pumpAmount(let id, _): target = stopTargets[id] ?? id
      case .stopUndone(let id):
        guard let owner = stopTargets[id] else {
          if byID[id] == nil { held += 1 }
          continue
        }
        target = owner
      default: continue
      }
      guard histories[target] != nil else {
        if byID[target] == nil { held += 1 }
        continue
      }
      let nursing = histories[target]?.root.kind.isNursingStart == true
      switch event.kind {
      case .nursingStop where nursing, .pumpStop where histories[target]?.root.kind == .pumpStart:
        histories[target]?.stops.append(event)
      case .nursingSwitch where nursing: histories[target]?.switches.append(event)
      case .pumpAmount: histories[target]?.amounts.append(event)
      case .stopUndone: histories[target]?.undos.append(event)
      case .correction: histories[target]?.corrections.append(event)
      default: break  // A stop or switch aimed at another kind of entry never applies.
      }
    }
    return (histories, held)
  }

  static func isRoot(_ kind: CareEvent.Kind) -> Bool {
    switch kind {
    case .bottle, .diaper, .growth, .note, .pump, .nursingStart, .pumpStart: true
    default: false
    }
  }

  /// §3.2 order `(w, c, id)`.
  static func precedes(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
    HybridClock.precedes((lhs.hlc, lhs.id), (rhs.hlc, rhs.id))
  }

  /// Earliest `at`; equal stops go to the lower HLC, then the lower ID.
  static func firstStop(_ stops: [CareEvent]) -> CareEvent? {
    stops.min { $0.date != $1.date ? $0.date < $1.date : precedes($0, $1) }
  }

  /// What a correction's author had seen. Legacy corrections (no `observed`) saw every
  /// earlier event of the entry, so single-phone histories keep their order. They always saw an
  /// imported feed's stop: it came with the feed, whatever clock another phone imported it with.
  static func observed(by correction: CareEvent, in history: History) -> Set<UUID> {
    guard case .correction(_, _, let observed) = correction.kind else { return [] }
    if !observed.isEmpty { return Set(observed) }
    return Set(
      history.all.filter { HuckleberryID.isImport($0.id) || precedes($0, correction) }.map(\.id))
  }

  static func replacement(_ correction: CareEvent) -> Entry? {
    if case .correction(_, let replacement, _) = correction.kind { return replacement }
    return nil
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
    }.max(by: precedes)

    func before(_ correction: CareEvent) -> Record {
      project(history.keeping(observed(by: correction, in: history)), nowMs: nowMs, memo: memo)
    }
    if let delete = liveDelete(in: history, before: before) {
      // Keeps the removed value and switch history: Undo restores exactly this.
      var record = before(delete)
      record.hidden = true
      return record
    }
    guard let winner, let value = replacement(winner) else { return raw(history, unobserved: nil) }
    let seen = observed(by: winner, in: history)
    var record = raw(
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
      }.max(by: precedes)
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
    history.corrections.filter { replacement($0) == nil }.filter { delete in
      // Another phone can hold the same weight in an older build's unit.
      let removed = before(delete).value.canonicalizingGrowth
      return !history.corrections.contains { undo in
        guard let restored = replacement(undo)?.canonicalizingGrowth else { return false }
        return observed(by: undo, in: history).contains(delete.id)
          && (restored == removed || restored == CareEvent.roundedEntry(removed))
      }
    }.max(by: precedes)
  }

  /// Raw fold of the root's own follow-ups. `unobserved` starts from a correction's value and
  /// applies only events it hadn't seen: stops and switches only while still open.
  static func raw(_ history: History, unobserved base: Entry?) -> Record {
    let root = history.root
    let undone = Set(
      history.undos.compactMap { event -> UUID? in
        if case .stopUndone(let id) = event.kind { return id }
        return nil
      })
    let stops = history.stops.filter { !undone.contains($0.id) }
    func latestAmount(for target: UUID) -> Volume? {
      history.amounts.filter {
        if case .pumpAmount(let id, _) = $0.kind { return id == target }
        return false
      }.max(by: precedes).flatMap {
        if case .pumpAmount(_, let amount) = $0.kind { return amount }
        return nil
      }
    }
    switch (root.kind, base ?? Self.rootValue(root)) {
    case (.nursingStart(let rootSide), .nursing(let start, nil, let side)):
      return rawNursing(
        history, start: start, side: base == nil ? rootSide : side,
        stop: firstStop(stops))
    case (.pumpStart, .pumping(let start)):
      var record = Record(root: root, value: .pumping(start: start))
      guard let stop = firstStop(stops) else { return record }
      let end = max(start, stop.date)
      record.value = .pump(
        end: end, amount: latestAmount(for: stop.id), duration: end.timeIntervalSince(start))
      record.beforeStop = .pumping(start: start)
      (record.stopID, record.endedBy, record.clamped) = (stop.id, stop.by, stop.date < start)
      return record
    case (_, .pump(let end, let amount, let duration)):
      let target = root.kind == .pumpStart ? nil : root.id
      let added = target.flatMap(latestAmount(for:))
      return Record(root: root, value: .pump(end: end, amount: added ?? amount, duration: duration))
    case (_, let value):
      return Record(root: root, value: value)
    }
  }

  private static func rawNursing(
    _ history: History, start: Date, side: Side?, stop: CareEvent?
  ) -> Record {
    let end = stop.map { max(start, $0.date) }
    let switches = orderedSwitches(
      history.switches.filter { event in
        event.date >= start && end.map { event.date <= $0 } ?? true
      })
    var current = side
    if case .nursingSwitch(_, let latest) = switches.last?.kind { current = latest }
    var record = Record(
      root: history.root, value: .nursing(start: start, end: end, side: current),
      startSide: side, switches: switches)
    if let stop, let end {
      record.beforeStop = .nursing(start: start, end: nil, side: current)
      (record.stopID, record.endedBy, record.clamped) = (stop.id, stop.by, stop.date < start)
      record.nursingStretches = NursingSplit.replay(
        start: start, end: end, side: side, switches: switches)
    }
    return record
  }

  private static func orderedSwitches(_ switches: [CareEvent]) -> [CareEvent] {
    switches.sorted { $0.date != $1.date ? $0.date < $1.date : precedes($0, $1) }
  }

  static func rootValue(_ root: CareEvent) -> Entry {
    switch root.kind {
    case .bottle(let amount, let milk): .bottle(date: root.date, amount: amount, milk: milk)
    case .diaper(let kind): .diaper(date: root.date, kind: kind)
    case .growth(let measurement): .growth(date: root.date, measurement: measurement)
    case .note(let text): .note(date: root.date, text: text)
    case .nursingStart(let side): .nursing(start: root.date, end: nil, side: side)
    case .pumpStart: .pumping(start: root.date)
    case .pump(let amount, let duration): .pump(end: root.date, amount: amount, duration: duration)
    default: preconditionFailure("Only roots have entries")
    }
  }
}
