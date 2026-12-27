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

  var isClosedSession: Bool {
    switch self {
    case .nursing(_, let end, _): end != nil
    case .pump: true
    default: false
    }
  }

  /// A session nobody has stopped yet.
  var isRunning: Bool { sortGroup < 2 }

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
  public let nursingSplit: NursingSplit?
  public let shownNursingSide: Side?

  public init(id: UUID, value: Entry) {
    self.init(id: id, value: value, nursingStretches: [])
  }

  init(id: UUID, value: Entry, nursingStretches: [NursingStretch]) {
    self.id = id
    self.value = value
    nursingSplit = NursingSplit(nursingStretches)
    if case .nursing(_, _, let side) = value {
      shownNursingSide =
        nursingSplit != nil || nursingStretches.contains(where: { $0.side == .both })
        ? .both : nursingStretches.first?.side ?? side
    } else {
      shownNursingSide = nil
    }
  }
}

extension CareEvent.Kind {
  var isNursingStart: Bool {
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
    public let by: UUID?  // swiftlint:disable:this identifier_name
    /// Author of the stop (or edit) that set the end.
    public let endedBy: UUID?
    /// The earliest stop came before the start; the end was clamped to it.
    public let clamped: Bool
  }

  private var records: [UUID: Record] = [:]
  private var stopOwners: [UUID: UUID] = [:]
  public private(set) var entries: [TimelineEntry] = []
  /// Stops, switches, corrections, amounts and undos whose target hasn't arrived: invisible.
  public private(set) var heldCount = 0

  /// `now` enables §3.2 quarantine: a correction stamped over 24 h ahead can't win yet.
  public init(events: [CareEvent], now: Date? = nil) {
    let (histories, held) = Self.index(events)
    heldCount = held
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
    }.map {
      TimelineEntry(
        id: $0.key, value: $0.value.value, nursingStretches: $0.value.nursingStretches)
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
  public static func observedIDs(
    for entryID: UUID, in events: [CareEvent], replacingNursingSplit: Bool = false
  ) -> [UUID] {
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
        case .nursingSwitch(let id, _): id == entryID && !replacingNursingSplit
        case .nursingStop(let id), .pumpStop(let id),
          .correction(let id, _, _):
          id == entryID
        case .pumpAmount(let target, _): target == entryID || stops.contains(target)
        case .stopUndone(let target): stops.contains(target)
        default: event.id == entryID
        }
      return related ? event.id : nil
    }
  }

  /// How many entries these events belong to. A finished session is several events, one entry.
  public static func entryCount(of ids: Set<UUID>, in events: [CareEvent]) -> Int {
    guard !ids.isEmpty else { return 0 }
    let histories = index(events).histories.values
    let known = histories.map { Set($0.all.map(\.id)).intersection(ids) }.filter { !$0.isEmpty }
    return known.count + ids.subtracting(known.joined()).count
  }

  public func nursingSwitches(for id: UUID) -> [CareEvent] {
    guard let record = records[id], !record.hidden else { return [] }
    return record.switches
  }

  func nursingSplit(for id: UUID) -> NursingSplit? {
    guard let record = records[id], !record.hidden else { return nil }
    return NursingSplit(record.nursingStretches)
  }

  func startSide(for id: UUID) -> Side? { records[id]?.startSide }

  func recordedStart(for id: UUID) -> Date? { records[id]?.root.date }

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

  public func undoReplacement(stopID: UUID) -> TimelineEntry? {
    guard let id = stopOwners[stopID], let record = records[id], !record.hidden,
      record.stopID == stopID, let open = record.beforeStop
    else { return nil }
    return TimelineEntry(id: id, value: open)
  }
}

extension Timeline {
  /// §3.4: nursing and pump transitions check the projection by session ID, not file order.
  /// A closed session writes nothing. Journal checks local write times separately.
  func transition(_ kind: CareEvent.Kind) throws -> AppendOutcome? {
    switch kind {
    case .nursingStart where openSessions.contains(where: { $0.kind == .nursing }):
      throw JournalError.invalidNursingTransition
    case .pumpStart where openSessions.contains(where: { $0.kind == .pumping }):
      throw JournalError.invalidPumpTransition
    case .nursingStop(let id), .nursingSwitch(let id, _):
      return try ended(id, .nursing, JournalError.invalidNursingTransition)
    case .pumpStop(let id):
      return try ended(id, .pumping, JournalError.invalidPumpTransition)
    default: return nil
    }
  }

  func ended(_ id: UUID, _ kind: SessionKind, _ error: JournalError) throws -> AppendOutcome? {
    guard let session = session(id), session.kind == kind else { throw error }
    return session.end.map { .alreadyStopped(by: session.endedBy, at: $0) }
  }
}
