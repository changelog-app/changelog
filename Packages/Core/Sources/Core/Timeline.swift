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

public struct Timeline: Sendable {
  private struct Record: Sendable {
    let order: Int
    var value: Entry
    var hidden = false
    var startSide: Side?
    var switches: [CareEvent] = []
    var stopID: UUID?
    var beforeStop: Entry?

    mutating func correct(to replacement: Entry?) {
      beforeStop = nil
      hidden = replacement == nil
      guard let replacement else { return }
      switch (value, replacement) {
      case (.pump, .pump): break  // The original stop remains the amount target.
      default: stopID = nil
      }
      defer { value = replacement }
      if case .nursing(_, _, let side) = replacement {
        // Time-only edits (and undo after delete) keep the original switch history.
        if case .nursing(_, _, let previous) = value, previous == side { return }
        startSide = side
      } else {
        startSide = nil
      }
      switches = []
    }

    mutating func stop(with event: CareEvent) -> Bool {
      guard !hidden else { return false }
      let open = value
      switch (event.kind, open) {
      case (.nursingStop, .nursing(let start, nil, let side)):
        value = .nursing(start: start, end: event.date, side: side)
      case (.pumpStop, .pumping(let start)) where event.date >= start:
        value = .pump(end: event.date, amount: nil, duration: event.date.timeIntervalSince(start))
      default: return false
      }
      beforeStop = open
      stopID = event.id
      return true
    }
  }

  private var records: [UUID: Record] = [:]
  private var stopOwners: [UUID: UUID] = [:]
  public private(set) var entries: [TimelineEntry] = []

  public init(events: [CareEvent]) {
    for (order, event) in events.enumerated() { apply(event, order: order) }
    entries = records.filter { !$0.value.hidden }.sorted {
      let (left, right) = ($0.value, $1.value)
      if left.value.sortGroup != right.value.sortGroup {
        return left.value.sortGroup < right.value.sortGroup
      }
      if left.value.date != right.value.date { return left.value.date > right.value.date }
      return left.order > right.order
    }.map { TimelineEntry(id: $0.key, value: $0.value.value) }
  }

  private mutating func apply(_ event: CareEvent, order: Int) {
    switch event.kind {
    case .bottle(let amount, let milk):
      records[event.id] = Record(
        order: order, value: .bottle(date: event.date, amount: amount, milk: milk))
    case .diaper(let kind):
      records[event.id] = Record(order: order, value: .diaper(date: event.date, kind: kind))
    case .growth(let measurement):
      records[event.id] = Record(
        order: order, value: .growth(date: event.date, measurement: measurement))
    case .note(let text):
      records[event.id] = Record(order: order, value: .note(date: event.date, text: text))
    case .nursingStart(let side):
      records[event.id] = Record(
        order: order, value: .nursing(start: event.date, end: nil, side: side), startSide: side)
    case .nursingSwitch(let id, let side):
      guard records[id]?.hidden == false, case .nursing(let start, nil, _) = records[id]?.value
      else { return }
      records[id]?.value = .nursing(start: start, end: nil, side: side)
      records[id]?.switches.append(event)
    case .nursingStop(let id), .pumpStop(let id):
      if records[id]?.stop(with: event) == true { stopOwners[event.id] = id }
    case .pumpStart:
      records[event.id] = Record(order: order, value: .pumping(start: event.date))
    case .pump(let amount, let duration):
      records[event.id] = Record(
        order: order, value: .pump(end: event.date, amount: amount, duration: duration))
    case .pumpAmount(let target, let amount):
      let id = stopOwners[target] ?? target
      guard acceptsPumpAmount(target: target),
        case .pump(let end, _, let duration) = records[id]?.value
      else { return }
      records[id]?.value = .pump(end: end, amount: amount, duration: duration)
    case .stopUndone(let stopID):
      guard let open = undoReplacement(stopID: stopID) else { return }
      records[open.id]?.value = open.value
      records[open.id]?.beforeStop = nil
      records[open.id]?.stopID = nil
    case .correction(let id, let replacement, _):
      records[id]?.correct(to: replacement)
    }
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
