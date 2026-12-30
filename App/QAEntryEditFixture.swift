#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// One synthetic entry of every kind on one day, among them a feed with a change of sides.
  enum QAEntryEditFixture {
    static func events(now: Date) -> [CareEvent] {
      func at(_ minutesAgo: Int) -> Date { now.addingTimeInterval(TimeInterval(-minutesAgo * 60)) }
      let feed = CareEvent(date: at(95), kind: .nursingStart(side: .left))
      return [
        CareEvent(
          date: at(300),
          kind: .growth(
            GrowthMeasurement(
              weight: Weight(value: 4200, unit: .grams),
              length: Length(value: 54, unit: .centimeters)))),
        CareEvent(date: at(240), kind: .note("Calm after the bath.")),
        CareEvent(
          date: at(180), kind: .pump(amount: Volume(value: 80, unit: .milliliters), duration: 1200)),
        CareEvent(date: at(140), kind: .diaper(.wet)),
        feed,
        CareEvent(date: at(83), kind: .nursingSwitch(startID: feed.id, side: .right)),
        CareEvent(date: at(75), kind: .nursingStop(startID: feed.id)),
        CareEvent(
          date: at(30),
          kind: .bottle(amount: Volume(value: 90, unit: .milliliters), milk: .breastMilk)),
      ]
    }
  }
#endif
