extension GrowthChartLayoutTests {
  struct Reading {
    let month: Int
    let day: Int
    let hour: Int
    let kilograms: Double

    init(_ month: Int, _ day: Int, _ kilograms: Double, hour: Int = 8) {
      self.month = month
      self.day = day
      self.hour = hour
      self.kilograms = kilograms
    }
  }

  enum Readings: CaseIterable {
    case one, full, loss, year, twoADay, spread, band, bandWeek

    var weights: [Reading] {
      switch self {
      case .one: [.init(11, 6, 5.7)]
      case .full:
        [
          .init(8, 6, 3.2), .init(9, 2, 4.13), .init(10, 1, 4.86), .init(10, 26, 5.39),
          .init(10, 29, 5.47),
          .init(11, 1, 5.56), .init(11, 6, 5.7),
        ]
      case .loss: [.init(8, 6, 3.2), .init(8, 8, 3.02), .init(8, 13, 3.1), .init(8, 18, 3.4)]
      case .year:
        [3.2, 4.2, 5.0, 5.7, 6.3, 6.8, 7.2, 7.5, 7.8, 8.1, 8.4, 8.6, 8.8, 9].enumerated()
          .map { .init(8 + $0.offset, 6, $0.element) }
      case .twoADay:
        [
          .init(11, 2, 5.5), .init(11, 2, 5.62, hour: 20), .init(11, 5, 5.6, hour: 7),
          .init(11, 5, 5.7, hour: 23),
        ]
      case .spread: [.init(8, 7, 3.2), .init(8, 13, 2.0), .init(8, 20, 5.4), .init(8, 27, 3.8)]
      case .band: [.init(8, 6, 3.2), .init(10, 26, 5.2), .init(12, 9, 6.3)]
      case .bandWeek: [.init(8, 6, 3.2), .init(9, 15, 4.3), .init(10, 5, 4.9)]
      }
    }

    /// Two weeks and six days after the last weighing: an estimate runs on to today.
    var today: Reading? {
      switch self {
      case .band: .init(12, 24, 0)
      case .bandWeek: .init(10, 11, 0)
      default: nil
      }
    }
  }
}
