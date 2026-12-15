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
    for event in events {
      switch event.kind {
      case .bottle:
        lastBottle = event
      case .diaper:
        lastDiaper = event
      case .nursingStart(let side):
        openNursing = event
        openSide = side
      case .nursingSwitch(let startID, let side):
        guard openNursing?.id == startID else { continue }
        openSide = side
      case .nursingStop(let startID):
        guard openNursing?.id == startID else { continue }
        lastNursing = openNursing
        lastNursingSide = openSide
        lastNursingEnd = event.date
        openNursing = nil
        openSide = nil
      }
    }
  }
}
