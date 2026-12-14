import Foundation

public struct Summary: Sendable {
  public private(set) var lastBottle: CareEvent?
  public private(set) var lastDiaper: CareEvent?
  public private(set) var openNursing: CareEvent?
  public private(set) var lastNursing: CareEvent?
  public private(set) var lastNursingEnd: Date?

  public init(events: [CareEvent]) {
    for event in events {
      switch event.kind {
      case .bottle:
        lastBottle = event
      case .diaper:
        lastDiaper = event
      case .nursingStart:
        openNursing = event
      case .nursingStop(let startID):
        guard openNursing?.id == startID else { continue }
        lastNursing = openNursing
        lastNursingEnd = event.date
        openNursing = nil
      }
    }
  }
}
