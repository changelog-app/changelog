import Foundation

public struct Summary: Sendable {
  public private(set) var lastBottle: CareEvent?
  public private(set) var lastDiaper: CareEvent?
  public private(set) var openNursing: CareEvent?
  public private(set) var openSide: Side?
  public private(set) var lastNursing: CareEvent?
  public private(set) var lastNursingSide: Side?
  public private(set) var lastNursingEnd: Date?

  public init(events: [CareEvent]) {
    self.init(timeline: Timeline(events: events))
  }

  public init(timeline: Timeline) {
    for entry in timeline.entries {
      switch entry.value {
      case .bottle(let date, let amount) where lastBottle == nil:
        lastBottle = CareEvent(id: entry.id, date: date, kind: .bottle(amount: amount))
      case .diaper(let date, let kind) where lastDiaper == nil:
        lastDiaper = CareEvent(id: entry.id, date: date, kind: .diaper(kind))
      case .nursing(let start, let end, let side):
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
