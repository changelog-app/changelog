import Foundation

extension Journal {
  static let growthCopyPrefix = "growth-history-"

  private var growthReceipt: URL { url.appendingPathExtension("growth-v1") }

  public var hasUpgradedGrowthStorage: Bool {
    get throws {
      guard !isolatedPractice, url.isFileURL else { throw JournalError.invalidLocation }
      do {
        try Self.verifyProtection(at: growthReceipt)
        return true
      } catch CocoaError.fileReadNoSuchFile {
        return false
      }
    }
  }

  /// Upgrade local history before the first edit. Later imports retain their stored units.
  public func upgradeGrowthStorage() throws {
    guard try !hasUpgradedGrowthStorage else { return }
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    if let candidate = try Self.canonicalGrowthHistory(bytes, replay: Self.replay(bytes)) {
      try withGrowthOriginal(bytes) { try staged.replace(url, with: candidate) }
    }
    // Missing and already-canonical journals also need a receipt before accepting other history.
    try staged.replace(growthReceipt, with: Data())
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
  static func canonicalGrowthHistory(_ bytes: Data, replay: Replay) -> Data? {
    var changed = Data()
    var offset = bytes.startIndex
    for line in replay.lines {
      guard let events = line.events, events.count == 1, let event = events.first,
        let replacement = canonicalGrowthLine(line.bytes, event: event, legacy: line.legacy)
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
  static func canonicalGrowthLine(_ bytes: Data, event: CareEvent, legacy: Bool) -> Data? {
    let path: [String]
    let growth: GrowthMeasurement
    let expected = event.canonicalizingGrowth
    guard expected != event else { return nil }
    switch expected.kind {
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
    // Serializers can disagree on duplicate keys. Keep the readable original unless the
    // candidate still fits a line and replays as the expected conversion.
    guard let object = try? JSONSerialization.jsonObject(with: bytes) as? Object,
      let updated = converted(object, at: path[...], to: growth),
      let line = try? JSONSerialization.data(
        withJSONObject: updated, options: [.sortedKeys, .withoutEscapingSlashes]),
      line.count <= maximumLineBytes,
      let checked = try? classify(line).events?.first, CareEvent.sameRecord(expected, checked)
    else { return nil }
    return line
  }

  private typealias Object = [String: Any]

  private static func converted(
    _ object: Object, at path: ArraySlice<String>, to growth: GrowthMeasurement
  ) -> Object? {
    var result = object
    if let key = path.first {
      guard let child = object[key] as? Object,
        let updated = converted(child, at: path.dropFirst(), to: growth)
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
    replace("headCircumference", growth.headCircumference?.unit.rawValue, growth.headCircumference?.value)
    return changed ? result : nil
  }
}
