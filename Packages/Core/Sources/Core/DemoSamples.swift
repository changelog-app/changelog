import Foundation

func demoSamples(now: Date, author: UUID) -> [CareEvent] {
  let formula: CareEvent.Kind = .bottle(
    amount: Volume(value: 120, unit: .milliliters), milk: .formula)
  let growth = GrowthMeasurement(weight: Weight(value: 5.2, unit: .kilograms))
  let entries: [(TimeInterval, CareEvent.Kind)] = [
    (8_640_000, .growth(GrowthMeasurement(weight: Weight(value: 3.4, unit: .kilograms)))),
    (86_400, .growth(growth)),
    (52_000, formula),
    (41_600, formula),
    (31_200, formula),
    (31_800, .diaper(.wet)),
  ]
  return entries.map { age, kind in
    let caregiver =
      switch kind {
      case .bottle, .diaper: SyncSession.partnerID
      default: author
      }
    return CareEvent(date: now.addingTimeInterval(-age), kind: kind, by: caregiver)
  }
}
