#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// Synthetic readings for `-qaPercentiles`. Born August 6, 2026, a girl. `unset` has no birth date.
  /// `full`, `noDetails`, `noBirthDate` share their readings, `noSex` has one head size, `loss` the first week,
  /// `typo` 57 g instead of 5700 g.
  /// `band` meets every limit of the estimate on December 24, `bandWeek` on October 10.
  /// `weekLoss` lost weight over a week.
  enum QAPercentilesFixture: String {
    case one, three, year, month, unset, ends, full, noDetails, noBirthDate, noSex, loss, typo
    case band, bandWeek, weekLoss

    private struct Stored: Encodable { let own: BirthDetails }

    var events: [CareEvent] {
      switch self {
      case .one: [event(11, 6, 5.7)]
      case .three: [event(8, 6, 3.2), event(9, 6, 4.4), event(11, 6, 5.7)]
      case .year:
        [3.2, 4.2, 5.0, 5.7, 6.3, 6.8, 7.2, 7.5, 7.8, 8.1, 8.4, 8.6, 8.8].enumerated()
          .map { event(8 + $0.offset, 6, $0.element) }
      case .month:
        [
          event(11, 1, length: 590), event(11, 2, 5.5, length: 58.4),
          event(11, 6, 5.7, length: 59, head: 39), event(11, 15, 5.9), event(11, 27, 6.1),
        ]
      case .unset: [event(11, 2, 5.5), event(11, 5, 5.6), event(11, 6, 5.7)]
      case .full, .noDetails, .noBirthDate:
        [
          event(8, 6, 3.2), event(9, 2, 4.13), event(10, 1, 4.86, length: 55),
          event(10, 11, length: 56), event(10, 22, length: 57.5), event(10, 26, 5.39),
          event(10, 29, 5.47), event(10, 31, length: 58), event(11, 1, 5.56), event(11, 6, 5.7),
        ]
      case .noSex: [event(10, 22, head: 38.1)]
      case .loss: [event(8, 6, 3.2), event(8, 8, 3.02)]
      case .band: [event(8, 6, 3.2), event(10, 26, 5.2), event(12, 9, 6.3)]
      case .bandWeek: [event(8, 6, 3.2), event(9, 15, 4.3), event(10, 5, 4.9)]
      case .weekLoss: [event(8, 6, 3.4), event(8, 13, 3.2)]
      case .typo:
        [event(8, 6, 3.2), event(10, 1, 4.86), event(11, 2, 0.057), event(11, 6, 5.7)]
      case .ends:
        [
          event(8, 7, 3.2), event(8, 13, 2.0, length: 57), event(8, 20, 5.4, length: 45.5),
          event(8, 27, 3.8, length: 52.6, head: 36.2),
        ]
      }
    }

    static var chosen: Self? {
      UserDefaults.standard.string(forKey: "qaPercentiles").flatMap(Self.init(rawValue:))
    }

    private static let stamp = CareEvent.HLC(wall: 1, counter: 0)

    /// `-qaLogDetails both|sex`: what the log to join, or the backup, already has.
    static var logDetails: BirthDetailsRow? {
      guard let kind = UserDefaults.standard.string(forKey: "qaLogDetails") else { return nil }
      let birth = BirthDate(one.date(8, 4), calendar: .current)
      return BirthDetailsRow(
        details: BirthDetails(
          birthDate: kind == "both" ? BirthDetail(value: birth, stamp: stamp) : nil,
          sex: BirthDetail(value: .male, stamp: stamp)), revision: 1)
    }

    func details() throws -> Data {
      let stamp = Self.stamp
      let birth = BirthDate(date(8, 6), calendar: .current)
      return try JSONEncoder().encode(
        Stored(
          own: BirthDetails(
            birthDate: [.unset, .noDetails, .noBirthDate].contains(self)
              ? nil : BirthDetail(value: birth, stamp: stamp),
            sex: [.noDetails, .noSex].contains(self)
              ? nil : BirthDetail(value: .female, stamp: stamp))))
    }

    private func date(_ month: Int, _ day: Int) -> Date {
      let parts = DateComponents(year: 2026, month: month, day: day, hour: 8)
      return Calendar.current.date(from: parts) ?? .distantPast
    }

    private func event(
      _ month: Int, _ day: Int, _ kilograms: Double? = nil, length: Double? = nil,
      head: Double? = nil
    ) -> CareEvent {
      CareEvent(
        date: date(month, day),
        kind: .growth(
          GrowthMeasurement(
            weight: kilograms.map { Weight(value: $0, unit: .kilograms) },
            length: length.map { Length(value: $0, unit: .centimeters) },
            headCircumference: head.map { Length(value: $0, unit: .centimeters) })))
    }
  }
#endif
