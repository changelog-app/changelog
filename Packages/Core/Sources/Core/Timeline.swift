import Foundation

public enum Entry: Codable, Equatable, Sendable {
  case bottle(date: Date, amount: Volume?)
  case diaper(date: Date, kind: DiaperKind)
  case nursing(start: Date, end: Date?, side: Side?)
  case growth(date: Date, measurement: GrowthMeasurement)
  case note(date: Date, text: String)

  public var date: Date {
    switch self {
    case .bottle(let date, _), .diaper(let date, _), .nursing(let date, _, _),
      .growth(let date, _), .note(let date, _):
      date
    }
  }

  fileprivate var isRunning: Bool {
    if case .nursing(_, nil, _) = self { return true }
    return false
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

    mutating func correct(to replacement: Entry?) {
      hidden = replacement == nil
      guard let replacement else { return }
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
  }

  private let records: [UUID: Record]
  public let entries: [TimelineEntry]

  public init(events: [CareEvent]) {
    var records: [UUID: Record] = [:]
    for (order, event) in events.enumerated() {
      switch event.kind {
      case .bottle(let amount):
        records[event.id] = Record(order: order, value: .bottle(date: event.date, amount: amount))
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
        else { continue }
        records[id]?.value = .nursing(start: start, end: nil, side: side)
        records[id]?.switches.append(event)
      case .nursingStop(let id):
        guard
          records[id]?.hidden == false, case .nursing(let start, nil, let side) = records[id]?.value
        else { continue }
        records[id]?.value = .nursing(start: start, end: event.date, side: side)
      case .correction(let id, let replacement):
        records[id]?.correct(to: replacement)
      }
    }
    self.records = records
    entries = records.filter { !$0.value.hidden }.sorted {
      let (left, right) = ($0.value, $1.value)
      if left.value.isRunning != right.value.isRunning { return left.value.isRunning }
      if left.value.date != right.value.date { return left.value.date > right.value.date }
      return left.order > right.order
    }.map { TimelineEntry(id: $0.key, value: $0.value.value) }
  }

  public func nursingSwitches(for id: UUID) -> [CareEvent] {
    guard let record = records[id], !record.hidden else { return [] }
    return record.switches
  }

  func startSide(for id: UUID) -> Side? { records[id]?.startSide }

  func correctionTarget(_ id: UUID) -> (value: Entry, hidden: Bool)? {
    records[id].map { ($0.value, $0.hidden) }
  }
}
