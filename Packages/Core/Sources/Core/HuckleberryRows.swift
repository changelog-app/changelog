import Foundation

struct HuckleberryRows {
  private var entries: [ImportedEntry] = []
  var duplicateRows = 0
  private var runningFeeds = 0
  private var diaperSizes = 0
  private var diaperColors = 0
  private var diaperConsistencies = 0

  var file: HuckleberryFile {
    HuckleberryFile(
      entries: entries, duplicateRows: duplicateRows, runningFeeds: runningFeeds,
      diaperSizes: diaperSizes, diaperColors: diaperColors, diaperConsistencies: diaperConsistencies
    )
  }

  mutating func add(_ fields: [String], id: UUID, line: Int, calendar: Calendar) throws {
    let row = Row(fields: fields, id: id, error: .malformed(line: line))
    guard let start = LocalTime.date(fields[1], calendar: calendar), fields[8].isEmpty else {
      throw row.error
    }
    let end = try row.end(after: start, calendar: calendar)
    switch fields[0] {
    case "Feed" where fields[5] == "Bottle":
      entries.append(try row.bottle(start: start, end: end))
    case "Feed" where fields[5] == "Breast":
      if let entry = try row.nursing(start: start, end: end) {
        entries.append(entry)
      } else {
        runningFeeds += 1
      }
    case "Pump":
      entries.append(try row.pump(start: start, end: end))
    case "Diaper":
      try addDiaper(row, start: start, end: end)
    case "Growth":
      entries.append(try row.weight(start: start, end: end))
    default: throw row.error
    }
    if let note = try row.note(at: start) { entries.append(note) }
  }

  private mutating func addDiaper(_ row: Row, start: Date, end: Date?) throws {
    guard end == nil, row.fields[5].isEmpty else { throw row.error }
    let (kind, hasSize) = try row.diaper()
    entries.append(row.entry(.diaper, date: start, kind: .diaper(kind)))
    if hasSize { diaperSizes += 1 }
    if !row.duration.isEmpty { diaperColors += 1 }
    if !row.startCondition.isEmpty { diaperConsistencies += 1 }
  }
}

private struct Row {
  let fields: [String]
  let id: UUID
  let error: HuckleberryError
  var duration: String { fields[3] }
  var startCondition: String { fields[4] }
  var endCondition: String { fields[6] }

  func id(for role: String) -> UUID {
    HuckleberryID.make(fields: fields, role: role)
  }

  func entry(_ importKind: ImportKind, date: Date, kind: CareEvent.Kind) -> ImportedEntry {
    ImportedEntry(kind: importKind, events: [CareEvent(id: id, date: date, kind: kind)])
  }

  func end(after start: Date, calendar: Calendar) throws -> Date? {
    guard !fields[2].isEmpty else { return nil }
    guard let date = LocalTime.date(fields[2], calendar: calendar), date >= start else {
      throw error
    }
    return date
  }

  func note(at date: Date) throws -> ImportedEntry? {
    guard !fields[7].isEmpty else { return nil }
    guard let text = NoteText.normalized(fields[7]) else { throw error }
    let event = CareEvent(id: id(for: "note"), date: date, kind: .note(text))
    return ImportedEntry(kind: .note, events: [event])
  }

  func bottle(start: Date, end: Date?) throws -> ImportedEntry {
    guard end == nil, duration.isEmpty else { throw error }
    let milk: MilkType?
    switch startCondition {
    case "Formula": milk = .formula
    case "Breast Milk": milk = .breastMilk
    case "": milk = nil
    default: throw error
    }
    return try entry(.bottle, date: start, kind: .bottle(amount: volume(endCondition), milk: milk))
  }

  func pump(start: Date, end: Date?) throws -> ImportedEntry {
    guard fields[5].isEmpty else { throw error }
    let amount = try volume(startCondition)
    if !endCondition.isEmpty, try volume(endCondition) != amount { throw error }
    let elapsed = end.map { $0.timeIntervalSince(start) }
    if !duration.isEmpty, try seconds(duration) != elapsed { throw error }
    return entry(.pump, date: end ?? start, kind: .pump(amount: amount, duration: elapsed))
  }

  func nursing(start: Date, end: Date?) throws -> ImportedEntry? {
    let elapsed = end.map { $0.timeIntervalSince(start) }
    let reported = duration.isEmpty ? nil : try seconds(duration)
    if let elapsed, let reported, elapsed != reported { throw error }
    var times: [Character: TimeInterval] = [:]
    for cell in [startCondition, endCondition] where !cell.isEmpty {
      guard let side = cell.last, side == "R" || side == "L", times[side] == nil else {
        throw error
      }
      times[side] = try seconds(String(cell.dropLast()))
    }
    if !times.isEmpty, let total = reported ?? elapsed, times.values.reduce(0, +) != total {
      throw error
    }
    guard let end else { return nil }
    let side: Side? =
      switch ((times["L"] ?? 0) > 0, (times["R"] ?? 0) > 0) {
      case (true, true): .both
      case (true, false): .left
      case (false, true): .right
      case (false, false): nil
      }
    let root = CareEvent(id: id, date: start, kind: .nursingStart(side: side))
    let stop = CareEvent(id: id(for: "nursingStop"), date: end, kind: .nursingStop(startID: id))
    return ImportedEntry(kind: .nursing, events: [root, stop])
  }

  func diaper() throws -> (DiaperKind, Bool) {
    switch endCondition {
    case "Pee": return (.wet, false)
    case "Poo": return (.dirty, false)
    case "Both": return (.mixed, false)
    default:
      if let match = endCondition.wholeMatch(of: /(Pee|Poo):([^,:\s]*)/) {
        return (match.1 == "Pee" ? .wet : .dirty, !match.2.isEmpty)
      }
      if let match = endCondition.wholeMatch(of: /Both, pee:([^,:\s]*) poo:([^,:\s]*)/) {
        return (.mixed, !match.1.isEmpty || !match.2.isEmpty)
      }
      throw error
    }
  }

  func weight(start: Date, end: Date?) throws -> ImportedEntry {
    guard end == nil, duration.isEmpty, fields[5].isEmpty, endCondition.isEmpty else { throw error }
    let weight = try Weight(value: value(startCondition, suffix: "lbs.oz"), unit: .pounds)
    return entry(.weight, date: start, kind: .growth(GrowthMeasurement(weight: weight)))
  }

  private func volume(_ text: String) throws -> Volume {
    if text.hasSuffix("ml") {
      return try Volume(value: value(text, suffix: "ml"), unit: .milliliters)
    }
    return try Volume(value: value(text, suffix: "oz"), unit: .fluidOunces)
  }

  private func value(_ text: String, suffix: String) throws -> Double {
    guard text.hasSuffix(suffix) else { throw error }
    let digits = text.dropLast(suffix.count)
    guard digits.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?/) != nil,
      let number = Double(digits), number.isFinite, number > 0
    else { throw error }
    return number
  }

  private func seconds(_ text: String) throws -> TimeInterval {
    guard let match = text.wholeMatch(of: /([0-9]{2}):([0-5][0-9])/),
      let hours = Int(match.1), let minutes = Int(match.2)
    else { throw error }
    return TimeInterval((hours * 60 + minutes) * 60)
  }
}

private enum LocalTime {
  static func date(_ text: String, calendar: Calendar) -> Date? {
    guard let match = text.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2})/),
      let year = Int(match.1), year > 0, let month = Int(match.2), let day = Int(match.3),
      let hour = Int(match.4), hour < 24, let minute = Int(match.5), minute < 60
    else { return nil }
    let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    guard let anchor = calendar.date(from: parts),
      let candidate = calendar.date(
        bySettingHour: hour, minute: minute, second: 0, of: anchor,
        matchingPolicy: .strict, repeatedTimePolicy: .first, direction: .forward)
    else { return nil }
    // Calendar can advance a skipped local time or normalize a nonexistent date.
    let actual = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: candidate)
    guard actual == parts else { return nil }
    return candidate
  }
}
