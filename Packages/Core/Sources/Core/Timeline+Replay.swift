import Foundation

extension Timeline {
  static func project(_ history: History, nowMs: Int64?) -> Record {
    guard !history.corrections.isEmpty else { return raw(history, unobserved: nil) }
    return EntryReplay(history, nowMs: nowMs).record()
      ?? EntryReplay(history, nowMs: nowMs, byClock: true).record(limit: .max)
      ?? raw(history, unobserved: nil)
  }
}

/// Folds one entry with its corrections (sync-design §3.3). Undoing a delete or reading a split
/// needs the entry as a correction's author had seen it: a smaller history that folds like the
/// whole. All of those are listed first and folded smallest first, so nothing calls itself.
struct EntryReplay {
  /// Deletes that list each other can ask for 2^n folds. Written histories need about one for each
  /// correction.
  static let foldLimit = 4096

  private struct Correction {
    let event: CareEvent
    let replacement: Entry?
    /// What its author had seen, without itself.
    let seen: Members
    let listsItself: Bool
  }

  private struct Step {
    let members: Members
    let count: Int
    let winner: Int?
  }

  private let history: Timeline.History
  private let nowMs: Int64?
  /// Corrections in clock order, then the rest. `Members` holds positions in here.
  private let events: [CareEvent]
  private let corrections: [Correction]

  /// - Parameter byClock: Ignore what corrections list: each one saw every earlier correction.
  init(_ history: Timeline.History, nowMs: Int64?, byClock: Bool = false) {
    self.history = history
    self.nowMs = nowMs
    let ordered = history.corrections.sorted(by: Timeline.precedes)
    let events = ordered + history.raw
    self.events = events
    let positions = Dictionary(
      events.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    corrections = ordered.enumerated().map { position, event in
      var seen = Members(count: events.count)
      if case .correction(_, _, let observed) = event.kind, !observed.isEmpty, !byClock {
        for id in observed { positions[id].map { seen.insert($0) } }
      } else {
        // Legacy corrections (no `observed`) saw every earlier event of the entry, so single-phone
        // histories keep their order. They always saw an imported feed's stop: it came with the
        // feed, whatever clock another phone imported it with.
        for (other, earlier) in events.enumerated() {
          let imported = HuckleberryID.isImport(earlier.id) && !(byClock && other < ordered.count)
          if imported || Timeline.precedes(earlier, event) { seen.insert(other) }
        }
      }
      let listsItself = seen.contains(position)
      seen.remove(position)
      return Correction(
        event: event, replacement: Timeline.replacement(event), seen: seen,
        listsItself: listsItself)
    }
  }

  /// Nil above the limit. The same events need the same folds in every order of arrival.
  func record(limit: Int = Self.foldLimit) -> Timeline.Record? {
    guard let steps = steps(limit: limit) else { return nil }
    var records: [Members: Timeline.Record] = [:]
    var last: Timeline.Record?
    for step in steps {
      let record = fold(step, records)
      records[step.members] = record
      last = record
    }
    return last
  }

  /// How many folds the entry needs, nil above the limit.
  func foldCount(limit: Int = Self.foldLimit) -> Int? { steps(limit: limit)?.count }

  /// Every fold needed, smallest first; the whole entry comes last.
  private func steps(limit: Int) -> [Step]? {
    let whole = Members(count: events.count, full: true)
    let most = limit.addingReportingOverflow(corrections.count)
    var found: Set<Members> = [whole]
    var open = [whole]
    var steps: [Step] = []
    while let members = open.popLast() {
      let winner = winner(in: members)
      steps.append(Step(members: members, count: members.count, winner: winner))
      var needed = positions(in: members).filter { corrections[$0].replacement == nil }
      if let winner, readsBefore(corrections[winner].replacement) { needed.append(winner) }
      for position in needed {
        let before = members.intersection(corrections[position].seen)
        guard found.insert(before).inserted else { continue }
        guard most.overflow || found.count <= most.partialValue else { return nil }
        open.append(before)
      }
    }
    // A correction never sees itself, so what it needs is always smaller than what needs it.
    return steps.sorted { $0.count < $1.count }
  }

  private func readsBefore(_ replacement: Entry?) -> Bool {
    switch replacement {
    case .nursing: true
    case .pump: history.root.kind == .pumpStart
    default: false
    }
  }

  private func positions(in members: Members) -> [Int] {
    corrections.indices.filter(members.contains)
  }

  /// The latest correction that no other one had seen.
  private func winner(in members: Members) -> Int? {
    let present = positions(in: members)
    var superseded = Members(count: events.count)
    for position in present { superseded.formUnion(corrections[position].seen) }
    return present.last { position in
      let correction = corrections[position]
      return !correction.listsItself && !superseded.contains(position)
        && nowMs.map { !HybridClock.isQuarantined(correction.event.hlc, nowMs: $0) } ?? true
    }
  }

  private func fold(_ step: Step, _ records: [Members: Timeline.Record]) -> Timeline.Record {
    let kept = history.keeping(ids(of: step.members))
    func before(_ position: Int) -> Timeline.Record {
      let seen = step.members.intersection(corrections[position].seen)
      return records[seen, default: Timeline.raw(kept, unobserved: nil)]
    }
    if var removed = liveDelete(in: step.members, before: before) {
      // Keeps the removed value and switch history: Undo restores exactly this.
      removed.hidden = true
      return removed
    }
    guard let winner = step.winner, let value = corrections[winner].replacement else {
      return Timeline.raw(kept, unobserved: nil)
    }
    return Timeline.corrected(
      kept, by: corrections[winner].event, to: value, seen: ids(of: corrections[winner].seen),
      before: { before(winner) })
  }

  /// #279 choice A: a delete stays unless an Undo that saw it restores exactly what it removed.
  /// Concurrent or later ordinary edits never revive it.
  /// - Returns: The entry as the latest live delete removed it.
  private func liveDelete(
    in members: Members, before: (Int) -> Timeline.Record
  ) -> Timeline.Record? {
    let present = positions(in: members)
    let edits = present.reversed().compactMap { position in
      corrections[position].replacement.map { (corrections[position], $0.canonicalizingGrowth) }
    }
    for delete in present.reversed() where corrections[delete].replacement == nil {
      let record = before(delete)
      // Another phone can hold the same weight in an older build's unit.
      let removed = record.value.canonicalizingGrowth
      let rounded = CareEvent.roundedEntry(removed)
      let undone = edits.contains { undo, restored in
        undo.seen.contains(delete) && (restored == removed || restored == rounded)
      }
      if !undone { return record }
    }
    return nil
  }

  private func ids(of members: Members) -> Set<UUID> {
    Set(events.indices.filter(members.contains).map { events[$0].id })
  }
}

/// A set of positions, one bit each: thousands of them stay small.
private struct Members: Hashable {
  private var words: [UInt64]

  init(count: Int, full: Bool = false) {
    words = Array(repeating: 0, count: (count + 63) / 64)
    if full { for position in 0..<count { insert(position) } }
  }

  var count: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }

  func contains(_ position: Int) -> Bool { words[position / 64] & (1 << (position % 64)) != 0 }

  mutating func insert(_ position: Int) { words[position / 64] |= 1 << (position % 64) }

  mutating func remove(_ position: Int) { words[position / 64] &= ~(1 << (position % 64)) }

  mutating func formUnion(_ other: Self) {
    for index in words.indices { words[index] |= other.words[index] }
  }

  func intersection(_ other: Self) -> Self {
    var shared = self
    for index in words.indices { shared.words[index] &= other.words[index] }
    return shared
  }
}
