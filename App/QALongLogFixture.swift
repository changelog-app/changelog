#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// About eight months of synthetic entries, to measure how Today opens and scrolls.
  enum QALongLogFixture {
    static func events(now: Date, days: Int = 240) -> [CareEvent] {
      let calendar = Calendar.current
      let today = calendar.startOfDay(for: now)
      return (0..<days).reversed().flatMap { back -> [CareEvent] in
        guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return [] }
        return (0..<8).flatMap { index -> [CareEvent] in
          let date = day.addingTimeInterval(TimeInterval((index * 3 * 60 + 20) * 60))
          guard date < now.addingTimeInterval(-3600) else { return [] }
          let diaper = CareEvent(
            date: date + 600, kind: .diaper(index.isMultiple(of: 3) ? .dirty : .wet))
          if index.isMultiple(of: 2) {
            let amount = Volume(value: Double(90 + (back + index) % 3 * 15), unit: .milliliters)
            return [
              CareEvent(date: date, kind: .bottle(amount: amount, milk: .formula)), diaper,
            ]
          }
          let start = CareEvent(
            date: date, kind: .nursingStart(side: back % 2 == 0 ? .left : .right))
          return [
            start, CareEvent(date: date + 900, kind: .nursingStop(startID: start.id)), diaper,
          ]
        }
      }
    }
  }
#endif
