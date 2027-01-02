import Foundation

public enum NextFeedEstimate: Equatable, Sendable {
  case off
  case noFeed
  case running
  case around(Date)
}

public struct Summary: Equatable, Sendable {
  let entries: [TimelineEntry]
  public private(set) var lastBottle: CareEvent?
  public private(set) var lastDiaper: CareEvent?
  public private(set) var openNursing: CareEvent?
  public private(set) var openSide: Side?
  public private(set) var lastNursing: CareEvent?
  public private(set) var lastNursingSide: Side?
  public private(set) var lastNursingSplit: NursingSplit?
  public private(set) var lastNursingEnd: Date?
  private(set) var lastFeedStart: Date?
  /// The pump that started last.
  public private(set) var lastPump: TimelineEntry?
  public private(set) var lastPumpAmount: Volume?
  /// Minutes of the newest pump with a length in `pumpLengths`.
  public private(set) var lastPumpLength: Int?
  /// How far to count back from a pump's end to its start while nobody gave a length.
  public var pumpCountBack: Int { lastPumpLength ?? Self.defaultPumpLength }
  public static let defaultPumpLength = 15
  public static let pumpLengths = 1...90
  /// Every open session, all kinds, newest first. `openNursing` = newest feed.
  public private(set) var openSessions: [Timeline.Session] = []

  public var lastMilkType: MilkType? {
    guard case .bottle(_, let milk) = lastBottle?.kind else { return nil }
    return milk
  }

  /// The side opposite the last one used. Nil after a feed on both sides or without a side.
  public var nextNursingSide: Side? {
    switch lastNursingSplit?.stretches.last?.side ?? lastNursingSide {
    case .left: .right
    case .right: .left
    case .both, nil: nil
    }
  }

  public func nextFeedEstimate(intervalMinutes: Int) -> NextFeedEstimate {
    guard openNursing == nil else { return .running }
    guard intervalMinutes > 0 else { return .off }
    guard let start = lastFeedStart else { return .noFeed }
    return .around(start.addingTimeInterval(TimeInterval(intervalMinutes) * 60))
  }

  public init(events: [CareEvent]) {
    self.init(timeline: Timeline(events: events))
  }

  public init(timeline: Timeline) {
    entries = timeline.entries
    openSessions = timeline.openSessions
    for entry in timeline.entries {
      switch entry.value {
      case .bottle(let date, let amount, let milk) where lastBottle == nil:
        lastBottle = CareEvent(
          legacyID: entry.id, date: date, kind: .bottle(amount: amount, milk: milk))
        lastFeedStart = max(lastFeedStart ?? date, date)
      case .pump(_, let amount, let duration):
        lastPump = lastPump ?? entry
        lastPumpAmount = lastPumpAmount ?? amount
        let length = duration.flatMap { Int(exactly: ($0 / 60).rounded(.down)) }
        if lastPumpLength == nil, let length, Self.pumpLengths.contains(length) {
          lastPumpLength = length
        }
      case .diaper(let date, let kind) where lastDiaper == nil:
        lastDiaper = CareEvent(legacyID: entry.id, date: date, kind: .diaper(kind))
      case .nursing(let start, let end, let side):
        lastFeedStart = max(lastFeedStart ?? start, start)
        let event = CareEvent(
          legacyID: entry.id, date: start,
          kind: .nursingStart(side: timeline.startSide(for: entry.id)))
        if let end {
          if let previous = lastNursingEnd, previous >= end { continue }
          lastNursing = event
          lastNursingSide = entry.shownNursingSide
          lastNursingSplit = entry.nursingSplit
          lastNursingEnd = end
        } else if openNursing == nil {
          openNursing = event
          openSide = side
        }
      default: break
      }
    }
  }
}
