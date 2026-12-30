import Foundation

public enum GrowthUnits: String, Codable, Sendable {
  case metric, imperial
}

public enum BackupError: Error, Equatable {
  case invalidFile, unsupportedVersion
}

extension Journal {
  /// Never export a partial view of a journal written by a newer app.
  public func eventsForBackup() throws -> [CareEvent] {
    try prepareFile()
    let history = try replayed(Data(contentsOf: url))
    guard history.skipped == 0 else { throw JournalError.unsupportedHistory }
    return history.events
  }

  /// Only after unsupportedHistory. A failed reread or changed source can't prove a removal.
  public func newerEntriesAfterRefusal(archiveID: UUID? = nil) -> NewerEntries {
    do {
      let history: Replay
      if let archiveID {
        history = try archivedHistory(logID: archiveID)
      } else {
        guard url.isFileURL else { return .some }
        try Self.verifyProtection(at: url)
        history = try Self.replay(Data(contentsOf: url))
      }
      return history.skipped > 0 ? history.newerEntries : .some
    } catch {
      return .some
    }
  }
}

extension CareEvent {
  static func sameRecord(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
    lhs == rhs && lhs.hlc == rhs.hlc
  }
}

/// Keep submillisecond v1 timestamps (including correction payloads) when v2 would round them.
struct BackupEvent: Codable {
  private struct LegacyEvent: Encodable {
    let id: UUID
    let date: Date
    let kind: CareEvent.Kind

    init(_ event: CareEvent) {
      id = event.id
      date = event.date
      kind = event.kind
    }
  }

  let event: CareEvent

  init(event: CareEvent) { self.event = event }

  init(from decoder: Decoder) throws { event = try CareEvent(from: decoder) }

  func encode(to encoder: Encoder) throws {
    let legacyDate = event.date != CareEvent.roundedDate(event.date)
    let legacyEntry: Bool
    if case .correction(_, let replacement?, _) = event.kind {
      legacyEntry = replacement != CareEvent.roundedEntry(replacement)
    } else {
      legacyEntry = false
    }
    if legacyDate || legacyEntry {
      try LegacyEvent(event).encode(to: encoder)
    } else {
      try event.encode(to: encoder)
    }
  }

  static func journalLine(_ event: CareEvent, encoder: JSONEncoder) throws -> Data {
    let record = BackupEvent(event: event)
    let line = try encoder.encode(record)
    guard line.count > Journal.maximumLineBytes else { return line }

    let compact = JSONEncoder()
    compact.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let compactLine = try compact.encode(record)
    if compactLine.count <= Journal.maximumLineBytes { return compactLine }

    // A compact v1 record may fit where the v2 envelope does not. Never drop v2 metadata.
    let legacy = try compact.encode(LegacyEvent(event))
    guard legacy.count <= Journal.maximumLineBytes,
      try CareEvent.sameRecord(JSONDecoder().decode(CareEvent.self, from: legacy), event)
    else { throw JournalError.lineTooLong }
    return legacy
  }
}

public struct Backup: Sendable {
  private static let format = "changelog-backup"
  private static let version = 3

  public let exportedAt: Date
  public let events: [CareEvent]
  public let volumeUnit: VolumeUnit
  public let growthUnits: GrowthUnits
  /// With the removals, so that an older backup can't bring a removed value back.
  public let birthDetails: BirthDetails

  public var firstDate: Date? { events.lazy.map(\.date).min() }
  public var lastDate: Date? { events.lazy.map(\.date).max() }

  public init(
    events: [CareEvent], volumeUnit: VolumeUnit, growthUnits: GrowthUnits,
    birthDetails: BirthDetails = BirthDetails(), exportedAt: Date = Date()
  ) {
    self.events = events
    self.volumeUnit = volumeUnit
    self.growthUnits = growthUnits
    self.birthDetails = birthDetails
    self.exportedAt = exportedAt
  }

  private struct Header: Decodable {
    let format: String
    let version: Int
  }

  private struct Document: Codable {
    let format: String
    let version: Int
    let exportedAt: Date
    let events: [BackupEvent]
    let volumeUnit: VolumeUnit
    let growthUnits: GrowthUnits
    let birthDetails: BirthDetails?
  }

  public func encoded() throws -> Data {
    guard Set(events.map(\.id)).count == events.count else { throw BackupError.invalidFile }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(
      Document(
        // Older apps ask for an update instead of dropping details they don't know.
        format: Self.format, version: birthDetails.isUntouched ? 2 : 3, exportedAt: exportedAt,
        events: events.map(BackupEvent.init(event:)), volumeUnit: volumeUnit,
        growthUnits: growthUnits, birthDetails: birthDetails.isUntouched ? nil : birthDetails))
  }

  public static func decode(_ data: Data) throws -> Backup {
    do {
      guard !data.contains(0), !Journal.hasTrailingComma(data) else {
        throw BackupError.invalidFile
      }
      // JSONDecoder can skip malformed values in unrecognized fields.
      _ = try JSONSerialization.jsonObject(with: data)
      let decoder = JSONDecoder()
      let header = try decoder.decode(Header.self, from: data)
      guard header.format == format, header.version >= 1 else { throw BackupError.invalidFile }
      guard header.version <= version else { throw BackupError.unsupportedVersion }
      let document = try decoder.decode(Document.self, from: data)
      let events = document.events.map(\.event)
      guard Set(events.map(\.id)).count == events.count else { throw BackupError.invalidFile }
      return Backup(
        events: events, volumeUnit: document.volumeUnit, growthUnits: document.growthUnits,
        birthDetails: header.version >= 3
          ? document.birthDetails ?? BirthDetails() : BirthDetails(),
        exportedAt: document.exportedAt)
    } catch let error as BackupError {
      throw error
    } catch {
      throw BackupError.invalidFile
    }
  }
}
