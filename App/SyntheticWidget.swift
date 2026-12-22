#if DEBUG
  import Core
  import Foundation

  enum SyntheticWidget: String {
    case idle, running, both, right, dense, long, lateEstimate, careLong, careShort

    func snapshot(now: Date, practice: Bool = false) -> WidgetSnapshot {
      func ago(_ minutes: Int) -> Date { now - TimeInterval(minutes * 60) }
      func bottle(_ minutes: Int, _ amount: Double) -> CareEvent {
        CareEvent(
          date: ago(minutes), kind: .bottle(amount: Volume(value: amount, unit: .milliliters)))
      }
      func nursing(_ minutes: Int, _ side: Side) -> [CareEvent] {
        let start = CareEvent(date: ago(minutes), kind: .nursingStart(side: side))
        return [start, CareEvent(date: ago(minutes - 15), kind: .nursingStop(startID: start.id))]
      }

      // At 2:41 PM: six feeds today, five in the window. Mixed counts in both diaper totals.
      var events = [
        bottle(790, 90), bottle(390, 90), bottle(125, 120),
        CareEvent(date: ago(810), kind: .diaper(.dirty)),
        CareEvent(date: ago(690), kind: .diaper(.wet)),
        CareEvent(date: ago(505), kind: .diaper(.mixed)),
        CareEvent(date: ago(340), kind: .diaper(.wet)),
        CareEvent(date: ago(205), kind: .diaper(.mixed)),
        CareEvent(date: ago(45), kind: .diaper(.wet)),
      ]
      events += nursing(645, .left) + nursing(530, .right) + nursing(260, .left)
      switch self {
      case .idle: break
      case .lateEstimate: events.append(bottle(10, 120))
      case .long:
        events = [bottle(1565, 90), CareEvent(date: ago(1565), kind: .diaper(.wet))]
      case .careLong, .careShort:
        let feed = self == .careLong ? 779 : 45
        let diaper = self == .careLong ? 779 : 12
        events = [bottle(feed, 120), CareEvent(date: ago(diaper), kind: .diaper(.wet))]
      case .running, .both, .right:
        events.append(
          CareEvent(date: ago(12), kind: .nursingStart(side: self == .right ? .right : .left)))
        if self == .both { events.append(CareEvent(date: ago(6), kind: .pumpStart)) }
      case .dense:
        // 18 feeds and 11 diapers in 24 hours; 14 marks in 12 hours with clusters in both lanes.
        events += [655, 404, 385].map { bottle($0, 60) }
        events += (0..<9).map { bottle(900 + 60 * $0, 90) }
        events += [350, 935, 1055, 1265, 1375].map {
          CareEvent(date: ago($0), kind: .diaper(.wet))
        }
      }
      return WidgetSnapshot(
        summary: Summary(events: events), generatedAt: now, intervalMinutes: 180,
        practice: practice)
    }
  }
#endif
