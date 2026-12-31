import Foundation

public enum GrowthTableError: Error { case invalidFile }

/// The WHO growth standards by day of age, read from the CDC's file as published.
public struct GrowthTable: Sendable {
  public static let lastDay = 730

  struct Row: Equatable, Sendable {
    // swiftlint:disable identifier_name
    let l: Double
    let m: Double
    let s: Double
    // swiftlint:enable identifier_name

    func score(_ value: Double) -> Double {
      l == 0 ? log(value / m) / s : (pow(value / m, l) - 1) / (l * s)
    }

    func value(at score: Double) -> Double {
      l == 0 ? m * exp(s * score) : m * pow(1 + l * s * score, 1 / l)
    }
  }

  private let rows: [BabySex: [[TrendsGrowthField: Row]]]

  public init(csv: Data) throws {
    guard let text = String(data: csv, encoding: .utf8) else { throw GrowthTableError.invalidFile }
    let lines = text.split(whereSeparator: \.isNewline)
    let columns = lines.first?.split(separator: ",").map(String.init) ?? []
    guard
      columns == [
        "sex", "_agedays", "_wei_l", "_wei_m", "_wei_s", "_len_l", "_len_m", "_len_s", "_headc_l",
        "_headc_m", "_headc_s",
      ]
    else { throw GrowthTableError.invalidFile }
    var rows: [BabySex: [[TrendsGrowthField: Row]]] = [.female: [], .male: []]
    for line in lines.dropFirst() {
      let cells = line.split(separator: ",").compactMap { Double($0) }
      guard cells.count == columns.count, let sex: BabySex = [1: .male, 2: .female][cells[0]],
        cells[1] == Double(rows[sex]?.count ?? 0), cells[3] > 0, cells[4] > 0, cells[6] > 0,
        cells[7] > 0, cells[9] > 0, cells[10] > 0
      else { throw GrowthTableError.invalidFile }
      rows[sex]?.append([
        .weight: Row(l: cells[2], m: cells[3], s: cells[4]),
        .length: Row(l: cells[5], m: cells[6], s: cells[7]),
        .head: Row(l: cells[8], m: cells[9], s: cells[10]),
      ])
    }
    guard rows.values.allSatisfy({ $0.count == Self.lastDay + 1 }) else {
      throw GrowthTableError.invalidFile
    }
    self.rows = rows
  }

  func row(_ field: TrendsGrowthField, sex: BabySex, day: Int) -> Row? {
    guard let rows = rows[sex], rows.indices.contains(day) else { return nil }
    return rows[day][field]
  }

  /// Unrounded, for kilograms or centimeters. Nil outside the table and for a value the WHO's
  /// own limits call impossible.
  func score(_ field: TrendsGrowthField, _ value: Double, sex: BabySex, day: Int) -> Double? {
    guard value > 0, value.isFinite, let score = row(field, sex: sex, day: day)?.score(value),
      field.plausibleScores.contains(score)
    else { return nil }
    return score
  }

  /// From 1 to 99. Nil without a score.
  public func percentile(
    _ field: TrendsGrowthField, _ value: Double, sex: BabySex, day: Int
  ) -> Int? {
    guard let score = score(field, value, sex: sex, day: day) else { return nil }
    let share = 0.5 * erfc(-score / 2.0.squareRoot())
    return min(max(Int((share * 100).rounded()), 1), 99)
  }

  /// Kilograms or centimeters at the 25th, 50th and 75th percentile.
  public func lines(_ field: TrendsGrowthField, sex: BabySex, day: Int) -> [Double]? {
    let quartile = 0.674_489_750_196_081_7
    guard let row = row(field, sex: sex, day: day) else { return nil }
    return [-quartile, 0, quartile].map(row.value)
  }
}

extension TrendsGrowthField {
  fileprivate var plausibleScores: ClosedRange<Double> {
    switch self {
    case .weight: -6...5
    case .length: -6...6
    case .head: -5...5
    }
  }
}

extension GrowthMeasurement {
  /// Kilograms or centimeters as stored, never as displayed.
  func tableValue(_ field: TrendsGrowthField) -> Double? {
    switch field {
    case .weight: weight.map { $0.value(in: .grams) / 1000 }
    case .length: length?.value(in: .centimeters)
    case .head: headCircumference?.value(in: .centimeters)
    }
  }
}

/// The percentiles of one log. Exists only with a birth date and a sex.
public struct GrowthPercentiles: Sendable {
  let table: GrowthTable
  let birthDate: BirthDate
  let sex: BabySex
  let calendar: Calendar
  private var found: [UUID: [TrendsGrowthField: Int]] = [:]

  public init?(
    table: GrowthTable, details: BirthDetailValues, entries: [TimelineEntry], calendar: Calendar
  ) {
    guard let birthDate = details.birthDate, let sex = details.sex else { return nil }
    self.table = table
    self.birthDate = birthDate
    self.sex = sex
    self.calendar = calendar
    for entry in entries {
      guard case .growth(let date, let measurement) = entry.value else { continue }
      let day = age(on: date)
      for field in TrendsGrowthField.allCases {
        found[entry.id, default: [:]][field] = measurement.tableValue(field)
          .flatMap { table.percentile(field, $0, sex: sex, day: day) }
      }
    }
  }

  private func age(on date: Date) -> Int {
    birthDate.days(until: BirthDate(date, calendar: calendar))
  }

  public func percentile(_ field: TrendsGrowthField, of entry: UUID) -> Int? {
    found[entry]?[field]
  }

  /// Weights in kilograms, the rest in centimeters, for the age on that day.
  public func lines(_ field: TrendsGrowthField, on day: Date) -> [Double]? {
    table.lines(field, sex: sex, day: age(on: day))
  }
}
