import Foundation

extension Journal {
  static let growthCopyPrefix = "growth-history-"

  func migrateGrowthOnOpen() throws {
    guard !checkedGrowthMigration else { return }
    let bytes = try Data(contentsOf: url)
    if let candidate = try Self.canonicalGrowthHistory(bytes, replay: Self.replay(bytes)) {
      try withGrowthOriginal(bytes) { try staged.replace(url, with: candidate) }
    }
    checkedGrowthMigration = true
  }

  /// Copy independently of the live inode: a failed swap must not leave a writable alias.
  func withGrowthOriginal(_ bytes: Data, swap: () throws -> Void) throws {
    guard let stamp = CareEvent.milliseconds(now()) else { throw JournalError.verificationFailed }
    let copy = url.deletingLastPathComponent().appendingPathComponent(
      "\(Self.growthCopyPrefix)\(stamp)")
    let existing = FileManager.default.fileExists(atPath: copy.path)
    if existing {
      try Self.verifyProtection(at: copy)
      guard try Data(contentsOf: copy) == bytes else { throw JournalError.verificationFailed }
    } else {
      try staged.replace(copy, with: bytes)
    }
    do {
      try Self.verifyProtection(at: copy)
      try swap()
    } catch {
      if !existing { try? FileManager.default.removeItem(at: copy) }
      throw error
    }
  }

  /// Preserve every unaffected line and any torn tail, including when a later operation appends.
  static func canonicalGrowthHistory(_ bytes: Data, replay: Replay) throws -> Data? {
    var changed = Data()
    var offset = bytes.startIndex
    for line in replay.lines {
      guard let events = line.events, events.count == 1, let event = events.first,
        let replacement = try canonicalGrowthLine(line.bytes, event: event, legacy: line.legacy)
      else { continue }
      changed.append(bytes[offset..<line.bytes.startIndex])
      changed.append(replacement)
      offset = line.bytes.endIndex
    }
    guard offset != bytes.startIndex else { return nil }
    changed.append(bytes[offset...])
    return changed
  }

  /// Rewrite only quantity fields. Keep the v1 envelope (and submillisecond times), v2
  /// attribution/clock, correction observations, and any extra keys this reader doesn't know.
  static func canonicalGrowthLine(_ bytes: Data, event: CareEvent, legacy: Bool) throws -> Data? {
    let path: [String]
    let growth: GrowthMeasurement
    switch event.kind {
    case .growth(let measurement):
      path = legacy ? ["kind", "growth", "_0"] : ["measurement"]
      growth = measurement
    case .correction(_, .growth(_, let measurement), _):
      path =
        legacy
        ? ["kind", "correction", "replacement", "growth", "measurement"]
        : ["replacement", "measurement"]
      growth = measurement
    default: return nil
    }
    typealias Object = [String: Any]
    func converted(_ object: Object, at path: ArraySlice<String>) -> Object? {
      var result = object
      if let key = path.first {
        guard let child = object[key] as? Object,
          let updated = converted(child, at: path.dropFirst())
        else { return nil }
        result[key] = updated
        return result
      }
      var changed = false
      func replace(_ key: String, _ unit: String?, _ value: Double?) {
        guard let unit, let value, var field = object[key] as? Object,
          field["unit"] as? String != unit
        else { return }
        field["unit"] = unit
        field["value"] = value
        result[key] = field
        changed = true
      }
      replace("weight", growth.weight?.unit.rawValue, growth.weight?.value)
      replace("length", growth.length?.unit.rawValue, growth.length?.value)
      replace(
        "headCircumference", growth.headCircumference?.unit.rawValue,
        growth.headCircumference?.value)
      return changed ? result : nil
    }
    guard let object = try JSONSerialization.jsonObject(with: bytes) as? Object,
      let updated = converted(object, at: path[...])
    else { return nil }
    let line = try JSONSerialization.data(
      withJSONObject: updated, options: [.sortedKeys, .withoutEscapingSlashes])
    // Keep an otherwise readable original if its expanded quantities cannot fit one line.
    guard line.count <= maximumLineBytes else { return nil }
    guard let checked = try classify(line).events?.first, CareEvent.sameRecord(event, checked)
    else { throw JournalError.verificationFailed }
    return line
  }
}
