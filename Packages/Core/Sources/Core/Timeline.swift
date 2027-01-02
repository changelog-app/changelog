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

  fileprivate var sessionLength: TimeInterval {
    switch self {
    case .nursing(let start, let end?, _): end.timeIntervalSince(start)
    case .pump(_, _, let duration): duration ?? 0
    default: 0
    }
  }

  /// A session nobody has stopped yet.
  var isRunning: Bool { sortGroup < 2 }

  /// A running timer isn't uploaded, so a save without an upload would tell of one. Measurements are also added on
  /// Trends, where nothing else can be.
  var isUnsaid: Bool { if case .growth = self { true } else { isRunning } }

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
  /// No finished session is longer. Can be too high once that one was shortened or removed.
  private var longestSession: TimeInterval = 0

  /// `now` enables §3.2 quarantine: a correction stamped over 24 h ahead can't win yet.
  public init(events: [CareEvent], now: Date? = nil) {
    let (histories, held) = Self.index(events)
    heldCount = held
    let nowMs = now.flatMap(CareEvent.milliseconds)
    for (id, history) in histories {
      let record = Self.project(history, nowMs: nowMs)
      records[id] = record
      longestSession = max(longestSession, record.value.sessionLength)
      for stop in history.stops { stopOwners[stop.id] = id }
    }
    entries = records.filter { !$0.value.hidden }.sorted { Self.isAbove($0.value, $1.value) }
      .map { Self.entry(of: $0.value) }
  }

  private static func entry(of record: Record) -> TimelineEntry {
    TimelineEntry(
      id: record.root.id, value: record.value, nursingStretches: record.nursingStretches)
  }

  /// Running entries first, then newest first.
  private static func isAbove(_ lhs: Record, _ rhs: Record) -> Bool {
    if lhs.value.sortGroup != rhs.value.sortGroup {
      return lhs.value.sortGroup < rhs.value.sortGroup
    }
    if lhs.value.date != rhs.value.date { return lhs.value.date > rhs.value.date }
    return precedes(rhs.root, lhs.root)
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

  /// The entries whose session can last beyond `start`, newest first. Older ones are over by then, so that a check
  /// of one time doesn't read the whole log.
  func entries(reaching start: Date) -> ArraySlice<TimelineEntry> {
    let first = start.addingTimeInterval(-longestSession - 1)
    return entries.prefix { $0.value.isRunning || $0.value.date >= first }
  }

  /// All open sessions, every kind, newest start first. Two of one kind can follow a race.
  public var openSessions: [Session] {
    // Running entries sort first.
    let open = entries.prefix { $0.value.isRunning }.compactMap { entry in
      records[entry.id].flatMap { record in session(entry.id).map { ($0, record.root) } }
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

  /// `observedIDs(for:in:)` of every entry at once, so that no row has to scan the log.
  public static func observedIDs(in events: [CareEvent]) -> [UUID: [UUID]] {
    var stopTargets: [UUID: UUID] = [:]
    for event in events {
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id): stopTargets[event.id] = id
      default: break
      }
    }
    return events.reduce(into: [:]) { related, event in
      let entry: UUID
      switch event.kind {
      case .nursingSwitch(let id, _), .nursingStop(let id), .pumpStop(let id),
        .correction(let id, _, _):
        entry = id
      case .pumpAmount(let target, _): entry = stopTargets[target] ?? target
      case .stopUndone(let target):
        guard let owner = stopTargets[target] else { return }
        entry = owner
      default: entry = event.id
      }
      related[entry, default: []].append(event.id)
    }
  }

  /// Who logged the entry, also of one that is hidden now.
  public func author(of id: UUID) -> UUID? { records[id]?.root.by }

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

  /// Whether reports say nothing about a saved change, because that it was saved tells its kind.
  public func isUnsaid(_ event: CareEvent) -> Bool {
    let id: UUID? =
      switch event.kind {
      case .nursingStart, .pumpStart, .growth: event.id
      case .nursingSwitch(let id, _), .correction(let id, _, _): id
      case .stopUndone(let stop): stopOwners[stop]
      default: nil
      }
    return id.flatMap(correctionTarget)?.value.isUnsaid == true
  }

  public func undoReplacement(stopID: UUID) -> TimelineEntry? {
    guard let id = stopOwners[stopID], let record = records[id], !record.hidden,
      record.stopID == stopID, let open = record.beforeStop
    else { return nil }
    return TimelineEntry(id: id, value: open)
  }
}

extension Timeline {
  /// The same as folding `events + added`, but folds only the entries `added` belongs to. Nil if
  /// that takes a whole fold: something waits for its target or an ID is there twice.
  /// `self` must be the fold of `events` without a clock.
  func adding(_ added: [CareEvent], to events: [CareEvent]) -> Timeline? {
    guard heldCount == 0 else { return nil }
    var owners = stopOwners
    var roots: Set<UUID> = []
    for event in added {
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id): owners[event.id] = id
      case let kind where Self.isRoot(kind): roots.insert(event.id)
      default: break
      }
    }
    let touched = Set(added.map { Self.owner(of: $0, stops: owners) })
    let ids = Set(added.map(\.id))
    guard ids.count == added.count, touched.allSatisfy({ roots.contains($0) || records[$0] != nil })
    else { return nil }
    var related: [CareEvent] = []
    for event in events {
      if ids.contains(event.id) { return nil }
      if touched.contains(Self.owner(of: event, stops: owners)) { related.append(event) }
    }
    let (histories, held) = Self.index(related + added)
    guard held == 0 else { return nil }

    var timeline = self
    timeline.entries.removeAll { touched.contains($0.id) }
    for (id, history) in histories {
      let record = Self.project(history, nowMs: nil)
      timeline.records[id] = record
      timeline.longestSession = max(timeline.longestSession, record.value.sessionLength)
      for stop in history.stops { timeline.stopOwners[stop.id] = id }
      if !record.hidden { timeline.insert(record) }
    }
    return timeline
  }

  private mutating func insert(_ record: Record) {
    var (low, high) = (0, entries.count)
    while low < high {
      let middle = (low + high) / 2
      if let other = records[entries[middle].id], Self.isAbove(other, record) {
        low = middle + 1
      } else {
        high = middle
      }
    }
    entries.insert(Self.entry(of: record), at: low)
  }

  /// The entry an event belongs to; its own ID for a root.
  private static func owner(of event: CareEvent, stops: [UUID: UUID]) -> UUID {
    switch event.kind {
    case .nursingStop(let id), .pumpStop(let id), .nursingSwitch(let id, _),
      .correction(let id, _, _):
      id
    case .pumpAmount(let id, _), .stopUndone(let id): stops[id] ?? id
    default: event.id
    }
  }

  /// §3.4: nursing transitions check the projection by session ID, not file order.
  /// A closed session writes nothing. Journal checks local write times separately.
  func transition(_ kind: CareEvent.Kind) throws -> AppendOutcome? {
    switch kind {
    case .nursingStart where openSessions.contains(where: { $0.kind == .nursing }):
      throw JournalError.invalidNursingTransition
    case .nursingStop(let id), .nursingSwitch(let id, _):
      return try ended(id)
    default: return nil
    }
  }

  private func ended(_ id: UUID) throws -> AppendOutcome? {
    guard let session = session(id), session.kind == .nursing else {
      throw JournalError.invalidNursingTransition
    }
    return session.end.map { .alreadyStopped(by: session.endedBy, at: $0) }
  }
}
