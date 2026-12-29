#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// Synthetic log from Wednesday, October 21 to November 30, 2026, as in the approved Trends mockups.
  struct QATrendsFixture {
    static var events: [CareEvent] {
      var fixture = Self()
      fixture.october()
      fixture.november()
      return fixture.log
    }

    private var log: [CareEvent] = []

    private mutating func add(_ month: Int, _ day: Int, _ hour: Int, _ kind: CareEvent.Kind) {
      let parts = DateComponents(year: 2026, month: month, day: day, hour: hour)
      guard let date = Calendar.current.date(from: parts) else { return }
      log.append(CareEvent(date: date, kind: kind))
    }

    private mutating func bottle(
      _ month: Int, _ day: Int, _ hour: Int, _ amount: Double?, _ milk: MilkType?,
      unit: VolumeUnit = .milliliters
    ) {
      let volume = amount.map { Volume(value: $0, unit: unit) }
      add(month, day, hour, .bottle(amount: volume, milk: milk))
    }

    private mutating func nurse(
      _ month: Int, _ day: Int, _ hour: Int, _ side: Side?, minutes: Int
    ) {
      add(month, day, hour, .nursingStart(side: side))
      guard let start = log.last else { return }
      log.append(
        CareEvent(
          date: start.date + TimeInterval(minutes * 60), kind: .nursingStop(startID: start.id)))
    }

    /// From 8 PM back: wet, mixed, then the rest.
    private mutating func diapers(_ day: Int, wet: Int, mixed: Int, dirty: Int) {
      var kinds = [DiaperKind](repeating: .wet, count: wet)
      kinds.insert(contentsOf: [DiaperKind](repeating: .mixed, count: mixed), at: 1)
      kinds += [DiaperKind](repeating: .dirty, count: dirty)
      for (index, kind) in kinds.enumerated() { add(11, day, 20 - index * 2, .diaper(kind)) }
    }

    private mutating func october() {
      bottle(10, 21, 9, 2, .breastMilk, unit: .fluidOunces)
      bottle(10, 22, 9, 3, .formula, unit: .fluidOunces)
      bottle(10, 24, 9, 2, .breastMilk, unit: .fluidOunces)
      bottle(10, 24, 13, 1, .formula, unit: .fluidOunces)
      bottle(10, 25, 9, nil, .formula)
      nurse(10, 25, 13, nil, minutes: 12)
      bottle(10, 25, 16, 4, nil, unit: .fluidOunces)
      for (day, amount) in [(21, 2.0), (22, 3), (24, 4), (25, 2)] {
        add(10, day, 9, .pump(amount: Volume(value: amount, unit: .fluidOunces), duration: nil))
      }
      for day in 26...31 { feed(10, day) }
    }

    private mutating func november() {
      let feeds = [2: (90.0, 60.0), 3: (120, 90), 4: (60, 60), 6: (120, 60), 7: (150, 120)]
      let sessions = [2: 1, 3: 1, 4: 2, 6: 1, 7: 1, 8: 1]
      let changes = [
        2: (4, 1, 1), 3: (3, 0, 2), 4: (5, 0, 2), 5: (3, 1, 2), 6: (2, 0, 1), 7: (4, 1, 2),
        8: (4, 1, 1),
      ]
      for day in 1...30 where day != 12 {
        feed(11, day, amounts: day == 5 ? (180, 60) : day == 8 ? (90, 90) : feeds[day])
        if day == 5 { nurse(11, day, 16, .left, minutes: 8) }
        for index in 0..<(sessions[day] ?? 0) {
          nurse(11, day, 16 + index * 3, index == 0 ? .left : .right, minutes: 10 + day)
        }
        let (wet, mixed, dirty) = changes[day] ?? (3 + day % 3, day % 4 == 0 ? 1 : 0, 1 + day % 2)
        diapers(day, wet: wet, mixed: mixed, dirty: dirty)
      }
      for day in 1...30 { pump(day) }
      for (day, kilograms) in [(2, 4.9), (9, 5.05), (19, 5), (29, 5.2)] {
        let measurement = GrowthMeasurement(
          weight: Weight(value: kilograms, unit: .kilograms),
          length: day == 29 ? Length(value: 57, unit: .centimeters) : nil)
        add(11, day, 12, .growth(measurement))
      }
    }

    private mutating func feed(_ month: Int, _ day: Int, amounts: (Double, Double)? = nil) {
      let amounts = amounts ?? (Double(90 + day % 4 * 30), Double(30 + day % 3 * 30))
      bottle(month, day, 9, amounts.0, .breastMilk)
      bottle(month, day, 13, amounts.1, .formula)
    }

    private mutating func pump(_ day: Int) {
      func amount(_ milliliters: Double) -> CareEvent.Kind {
        .pump(amount: Volume(value: milliliters, unit: .milliliters), duration: nil)
      }
      switch day {
      case 11, 22: break
      case 30:
        add(11, day, 9, amount(60))
        add(11, day, 13, .pump(amount: nil, duration: nil))
        add(11, day, 16, amount(90))
      default:
        let volume = day % 7 == 0 ? 180.0 : day % 4 == 0 ? 50 : day % 3 == 0 ? 150 : 100
        add(11, day, 9, amount(volume))
      }
    }
  }
#endif
