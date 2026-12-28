#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  enum QANursingSplitFixture: String {
    case standard, tray

    func events(now: Date) -> [CareEvent] {
      let minute: TimeInterval = 60
      let end = self == .standard ? now : now - 23.5 * minute
      let start = CareEvent(
        date: end - (self == .standard ? 18 : 6.5) * minute, kind: .nursingStart(side: .left))
      let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id))
      func change(to side: Side, at date: Date) -> CareEvent {
        CareEvent(date: date, kind: .nursingSwitch(startID: start.id, side: side))
      }

      switch self {
      case .standard:
        return QATrendsFixture.events + [
          CareEvent(date: now - 24 * minute, kind: .diaper(.wet)),
          start, change(to: .right, at: end - 12 * minute),
          change(to: .left, at: end - 4 * minute), stop,
        ]
      case .tray:
        let bottle = CareEvent(
          date: now - 15 * minute,
          kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula))
        return QATrendsFixture.events + [
          start, CareEvent(date: now - 25 * minute, kind: .diaper(.wet)),
          change(to: .right, at: end - 30), stop, bottle,
        ]
      }
    }
  }
#endif
