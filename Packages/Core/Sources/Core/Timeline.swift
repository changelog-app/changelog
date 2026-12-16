import Foundation

public enum Entry: Codable, Equatable, Sendable {
  case bottle(date: Date, amount: Volume?, milk: MilkType? = nil)
  case diaper(date: Date, kind: DiaperKind)
  case nursing(start: Date, end: Date?, side: Side?)
  case growth(date: Date, measurement: GrowthMeasurement)
  case note(date: Date, text: String)
  case pumping(start: Date)
  case pump(end: Date, amount: Volume?, duration: TimeInterval?)

  public var date: Date {
    switch self {
    case .bottle(let date, _, _), .diaper(let date, _), .nursing(let date, _, _),
      .growth(let date, _), .note(let date, _), .pumping(let date):
      date
    case .pump(let end, _, let duration): end.addingTimeInterval(-(duration ?? 0))
    }
  }

  fileprivate var isClosedSession: Bool {
    switch self {
    case .nursing(_, let end, _): end != nil
    case .pump: true
    default: false
    }
  }

  fileprivate var sortGroup: Int {
    switch self {
    case .nursing(_, nil, _): 0
    case .pumping: 1
    default: 2
    }
  }
}

public struct TimelineEntry: Equatable, Identifiable, Sendable {
  public let id: UUID
  public let value: Entry

  public init(id: UUID, value: Entry) {
    self.id = id
    self.value = value
  }
}

extension CareEvent.Kind {
  fileprivate var isNursingStart: Bool {
    if case .nursingStart = self { return true }
    return false
  }
}

/// Order-free projection of an event set (sync-design §3.3). Every arrival order folds alike.
public struct Timeline: Sendable {
  public enum SessionKind: Equatable, Sendable { case nursing, pumping }

  public struct Session: Equatable, Sendable {
    public let kind: SessionKind
    /// Start event ID; the entry ID.
    public let id: UUID
    public let start: Date
    public let end: Date?
    public let side: Side?
    /// Who started it.
    public let by: UUID?
    /// Author of the stop (or edit) that set the end.
    public let endedBy: UUID?
    /// The earliest stop came before the start; the end was clamped to it.
    public let clamped: Bool
  }

  /// Everything one entry's projection reads: its root, raw follow-ups and corrections.
  private struct History {
    let root: CareEvent
    var stops: [CareEvent] = []
    var switches: [CareEvent] = []
    var amounts: [CareEvent] = []
    var undos: [CareEvent] = []
    var corrections: [CareEvent] = []

    var raw: [CareEvent] { [root] + stops + switches + amounts + undos }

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

  private struct Record: Sendable {
    let root: CareEvent
    var value: Entry
    var hidden = false
    var startSide: Side?
    var switches: [CareEvent] = []
    /// Stop that set the end; pump amounts and Undo stop target it.
    var stopID: UUID?
    /// Open value an Undo stop restores.
    var beforeStop: Entry?
    var endedBy: UUID?
    var clamped = false
  }

  private var records: [UUID: Record] = [:]
  private var stopOwners: [UUID: UUID] = [:]
  public private(set) var entries: [TimelineEntry] = []
  /// Stops, switches, corrections, amounts and undos whose target hasn't arrived: invisible.
  public private(set) var heldCount = 0

  /// `now` enables §3.2 quarantine: a correction stamped over 24 h ahead can't win yet.
  public init(events: [CareEvent], now: Date? = nil) {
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
          if byID[id] == nil { heldCount += 1 }
          continue
        }
        target = owner
      default: continue
      }
      guard histories[target] != nil else {
        if byID[target] == nil { heldCount += 1 }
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
    let nowMs = now.flatMap(CareEvent.milliseconds)
    for (id, history) in histories {
      let record = Self.project(history, nowMs: nowMs)
      records[id] = record
      for stop in history.stops { stopOwners[stop.id] = id }
    }
    entries = records.filter { !$0.value.hidden }.sorted { left, right in
      let (lhs, rhs) = (left.value, right.value)
      if lhs.value.sortGroup != rhs.value.sortGroup {
        return lhs.value.sortGroup < rhs.value.sortGroup
      }
      if lhs.value.date != rhs.value.date { return lhs.value.date > rhs.value.date }
      return Self.precedes(rhs.root, lhs.root)
    }.map { TimelineEntry(id: $0.key, value: $0.value.value) }
  }

  private static func isRoot(_ kind: CareEvent.Kind) -> Bool {
    switch kind {
    case .bottle, .diaper, .growth, .note, .pump, .nursingStart, .pumpStart: true
    default: false
    }
  }

  /// §3.2 order `(w, c, id)`.
  private static func precedes(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
    HybridClock.precedes((lhs.hlc, lhs.id), (rhs.hlc, rhs.id))
  }

  /// Earliest `at`; equal stops go to the lower HLC, then the lower ID.
  private static func firstStop(_ stops: [CareEvent]) -> CareEvent? {
    stops.min { $0.date != $1.date ? $0.date < $1.date : precedes($0, $1) }
  }

  /// What a correction's author had seen. Legacy corrections (no `observed`) saw every
  /// earlier event of the entry, so single-phone histories keep their order.
  private static func observed(by correction: CareEvent, in history: History) -> Set<UUID> {
    guard case .correction(_, _, let observed) = correction.kind else { return [] }
    if !observed.isEmpty { return Set(observed) }
    return Set((history.raw + history.corrections).filter { precedes($0, correction) }.map(\.id))
  }

  private static func replacement(_ correction: CareEvent) -> Entry? {
    if case .correction(_, let replacement, _) = correction.kind { return replacement }
    return nil
  }

  private static func project(_ history: History, nowMs: Int64?) -> Record {
    let corrections = history.corrections
    let candidates = corrections.filter { correction in
      !corrections.contains { observed(by: $0, in: history).contains(correction.id) }
    }
    let winner = candidates.filter { correction in
      nowMs.map { !HybridClock.isQuarantined(correction.hlc, nowMs: $0) } ?? true
    }.max(by: precedes)

    // Decision A (#279): a delete stays unless Undo restores exactly the value it removed.
    func before(_ correction: CareEvent) -> Record {
      project(history.keeping(observed(by: correction, in: history)), nowMs: nowMs)
    }
    let deletes = corrections.filter { replacement($0) == nil }.filter { delete in
      let removed = before(delete).value
      return !corrections.contains { undo in
        guard let restored = replacement(undo) else { return false }
        return observed(by: undo, in: history).contains(delete.id)
          && (restored == removed || restored == CareEvent.roundedEntry(removed))
      }
    }
    if let delete = deletes.max(by: precedes) {
      // Keeps the removed value and switch history: Undo restores exactly this.
      var record = before(delete)
      record.hidden = true
      return record
    }
    guard let winner, let value = replacement(winner) else { return raw(history, unobserved: nil) }
    let seen = observed(by: winner, in: history)
    var record = raw(
      history.keeping(Set(history.raw.map(\.id)).subtracting(seen)), unobserved: value)
    let previous = before(winner)
    if case .nursing(_, _, let side) = value {
      if case .nursing(_, _, side) = previous.value {
        record.startSide = previous.startSide
        record.switches = previous.switches + record.switches
      } else {
        record.startSide = side
      }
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

  /// Raw fold of the root's own follow-ups. `unobserved` starts from a correction's value and
  /// applies only events it hadn't seen: stops and switches only while still open.
  private static func raw(_ history: History, unobserved base: Entry?) -> Record {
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
      var record = Record(root: root, value: .nursing(start: start, end: nil, side: side))
      record.startSide = base == nil ? rootSide : side
      let stop = firstStop(stops)
      let end = stop.map { max(start, $0.date) }
      record.switches = history.switches.filter { event in
        event.date >= start && end.map { event.date <= $0 } ?? true
      }.sorted { $0.date != $1.date ? $0.date < $1.date : precedes($0, $1) }
      var current = side
      if case .nursingSwitch(_, let latest) = record.switches.last?.kind { current = latest }
      record.value = .nursing(start: start, end: end, side: current)
      if let stop, let end {
        record.beforeStop = .nursing(start: start, end: nil, side: current)
        (record.stopID, record.endedBy, record.clamped) = (stop.id, stop.by, stop.date < start)
        record.value = .nursing(start: start, end: end, side: current)
      }
      return record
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

  private static func rootValue(_ root: CareEvent) -> Entry {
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

  public func session(_ id: UUID) -> Session? {
    guard let record = records[id], !record.hidden else { return nil }
    switch record.value {
    case .nursing(let start, let end, let side):
      return Session(
        kind: .nursing, id: id, start: start, end: end, side: side, by: record.root.by,
        endedBy: record.endedBy, clamped: record.clamped)
    case .pumping(let start):
      return Session(
        kind: .pumping, id: id, start: start, end: nil, side: nil, by: record.root.by,
        endedBy: nil, clamped: false)
    case .pump(let end, _, _) where record.root.kind == .pumpStart:
      return Session(
        kind: .pumping, id: id, start: record.value.date, end: end, side: nil, by: record.root.by,
        endedBy: record.endedBy, clamped: record.clamped)
    default: return nil
    }
  }

  /// All open sessions, every kind, newest start first. Two of one kind can follow a race.
  public var openSessions: [Session] {
    let open = records.values.filter { !$0.hidden }.compactMap { record in
      session(record.root.id).flatMap { $0.end == nil ? ($0, record.root) : nil }
    }
    return open.sorted {
      $0.0.start != $1.0.start ? $0.0.start > $1.0.start : Self.precedes($1.1, $0.1)
    }.map(\.0)
  }

  /// Raw events and corrections on this phone, including activity no longer visible after an edit.
  public static func observedIDs(for entryID: UUID, in events: [CareEvent]) -> [UUID] {
    let stops = Set(
      events.compactMap { event -> UUID? in
        switch event.kind {
        case .nursingStop(let id), .pumpStop(let id): id == entryID ? event.id : nil
        default: nil
        }
      })
    return events.compactMap { event in
      let related =
        switch event.kind {
        case .nursingSwitch(let id, _), .nursingStop(let id), .pumpStop(let id),
          .correction(let id, _, _):
          id == entryID
        case .pumpAmount(let target, _): target == entryID || stops.contains(target)
        case .stopUndone(let target): stops.contains(target)
        default: event.id == entryID
        }
      return related ? event.id : nil
    }
  }

  public func nursingSwitches(for id: UUID) -> [CareEvent] {
    guard let record = records[id], !record.hidden else { return [] }
    return record.switches
  }

  func startSide(for id: UUID) -> Side? { records[id]?.startSide }

  func correctionTarget(_ id: UUID) -> (value: Entry, hidden: Bool)? {
    records[id].map { ($0.value, $0.hidden) }
  }

  public func pumpAmountTarget(for entryID: UUID) -> UUID? {
    guard let record = records[entryID], !record.hidden, case .pump = record.value else {
      return nil
    }
    return record.stopID ?? entryID
  }

  func acceptsPumpAmount(target: UUID) -> Bool {
    pumpAmountTarget(for: stopOwners[target] ?? target) == target
  }

  func undoReplacement(stopID: UUID) -> TimelineEntry? {
    guard let id = stopOwners[stopID], let record = records[id], !record.hidden,
      record.stopID == stopID, let open = record.beforeStop
    else { return nil }
    return TimelineEntry(id: id, value: open)
  }
}
