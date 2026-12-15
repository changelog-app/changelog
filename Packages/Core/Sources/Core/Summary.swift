import Foundation

public enum NextFeedEstimate: Equatable, Sendable {
  case off
  case noFeed
  case running
  case around(Date)
}

public struct Summary: Sendable {
  public private(set) var lastBottle: CareEvent?
  public private(set) var lastDiaper: CareEvent?
  public private(set) var openNursing: CareEvent?
  public private(set) var openSide: Side?
  public private(set) var lastNursing: CareEvent?
  public private(set) var lastNursingSide: Side?
  public private(set) var lastNursingEnd: Date?
  private(set) var lastFeedStart: Date?

  public func nextFeedEstimate(intervalMinutes: Int) -> NextFeedEstimate {
    guard openNursing == nil else { return .running }
    guard intervalMinutes > 0 else { return .off }
    guard let start = [lastBottle?.date, lastNursing?.date].compactMap({ $0 }).max() else {
      return .noFeed
    }
    return .around(start.addingTimeInterval(TimeInterval(intervalMinutes) * 60))
  }

  public init(events: [CareEvent]) {
    self.init(timeline: Timeline(events: events))
  }

  public init(timeline: Timeline) {
    for entry in timeline.entries {
      switch entry.value {
      case .bottle(let date, let amount) where lastBottle == nil:
        lastBottle = CareEvent(id: entry.id, date: date, kind: .bottle(amount: amount))
        lastFeedStart = max(lastFeedStart ?? date, date)
      case .diaper(let date, let kind) where lastDiaper == nil:
        lastDiaper = CareEvent(id: entry.id, date: date, kind: .diaper(kind))
      case .nursing(let start, let end, let side):
        lastFeedStart = max(lastFeedStart ?? start, start)
        let event = CareEvent(
          id: entry.id, date: start, kind: .nursingStart(side: timeline.startSide(for: entry.id)))
        if let end {
          if let previous = lastNursingEnd, previous >= end { continue }
          lastNursing = event
          lastNursingSide = side
          lastNursingEnd = end
        } else {
          openNursing = event
          openSide = side
        }
      default: break
      }
    }
  }
}
