#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// Synthetic readings of the approved Growth drawer. The one of November 29 is logged by the test.
  enum QAGrowthFixture {
    static var events: [CareEvent] {
      [
        event(10, 20, GrowthMeasurement(length: Length(value: 21, unit: .inches))),
        event(11, 2, GrowthMeasurement(weight: weight(ounces: 0.8))),
        event(11, 19, GrowthMeasurement(weight: weight(ounces: 2.4))),
        event(12, 1, GrowthMeasurement(weight: weight(ounces: 3.2))),
      ]
    }

    private static func weight(ounces: Double) -> Weight {
      Weight(value: 9 + ounces / 16, unit: .pounds)
    }

    private static func event(
      _ month: Int, _ day: Int, _ measurement: GrowthMeasurement
    ) -> CareEvent {
      let parts = DateComponents(year: 2026, month: month, day: day, hour: 8)
      return CareEvent(
        date: Calendar.current.date(from: parts) ?? .distantPast, kind: .growth(measurement))
    }
  }
#endif
