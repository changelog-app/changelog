import Foundation

public enum JournalError: Error, Equatable {
  case invalidLocation
  case protectionUnavailable
  case duplicateEvent
  case invalidNursingTransition
  case invalidPumpTransition
  case invalidStopUndo
  case invalidCorrection(CorrectionError)
  case verificationFailed
}

/// Share one journal per file. Its parent directory must be dedicated to the journal.
public actor Journal {
  private struct TimersStopped: Codable {
    let date: Date
    let nursingStartID: UUID
    let pumpStartID: UUID
    let nursingStopID: UUID
    let pumpStopID: UUID

    var stops: [CareEvent] {
      [
        CareEvent(id: nursingStopID, date: date, kind: .nursingStop(startID: nursingStartID)),
        CareEvent(id: pumpStopID, date: date, kind: .pumpStop(startID: pumpStartID)),
      ]
    }
  }

  private let url: URL
  private let now: @Sendable () -> Date
  private let readBack: @Sendable (URL, UInt64) throws -> Data

  #if DEBUG && targetEnvironment(simulator)
    public enum SyntheticFault { case firstDiaper }
    private var syntheticFault: SyntheticFault?

    /// Fault injection never accepts a live journal URL.
    public init(simulating fault: SyntheticFault) {
      self.url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "QuickLogUITests/\(UUID())/events.jsonl")
      self.now = Date.init
      self.readBack = Self.readSuffix
      self.syntheticFault = fault
    }
  #endif

  public init(url: URL, now: @escaping @Sendable () -> Date = Date.init) {
    self.url = url
    self.now = now
    self.readBack = Self.readSuffix
  }

  init(url: URL, readBack: @escaping @Sendable (URL, UInt64) throws -> Data) {
    self.url = url
    self.now = Date.init
    self.readBack = readBack
  }

  public func load(recovering event: CareEvent? = nil) throws -> [CareEvent] {
    try prepareFile()
    if event != nil {
      // A failed append can leave readable bytes that have not reached storage.
      let writer = try FileHandle(forWritingTo: url)
      defer { try? writer.close() }
      try writer.synchronize()
    }
    let events = try Self.replay(Data(contentsOf: url)).events
    if let event, events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    return events
  }

  public func append(_ event: CareEvent, expecting value: Entry? = nil) throws {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let (events, offset) = try Self.replay(bytes)
    guard !events.contains(where: { $0.id == event.id }) else { throw JournalError.duplicateEvent }
    lazy var timeline = Timeline(events: events)
    lazy var summary = Summary(timeline: timeline)
    switch event.kind {
    case .correction(let id, let replacement):
      if let value, timeline.entries.first(where: { $0.id == id })?.value != value {
        throw JournalError.invalidCorrection(.entryChanged)
      }
      let error = CorrectionValidator.validate(
        entryID: id, replacement: replacement, timeline: timeline, now: now())
      if let error { throw JournalError.invalidCorrection(error) }
    case .nursingStart:
      guard summary.openNursing == nil else {
        throw JournalError.invalidNursingTransition
      }
    case .nursingStop(let startID), .nursingSwitch(let startID, _):
      guard let open = summary.openNursing, open.id == startID else {
        throw JournalError.invalidNursingTransition
      }
      if case .nursingStop = event.kind, event.date < open.date {
        throw JournalError.invalidNursingTransition
      }
    case .pumpStart:
      guard summary.openPump == nil else { throw JournalError.invalidPumpTransition }
    case .pumpStop(let startID):
      guard let open = summary.openPump, open.id == startID, event.date >= open.date else {
        throw JournalError.invalidPumpTransition
      }
    case .pumpAmount(let target, let amount):
      guard timeline.acceptsPumpAmount(target: target), amount.value > 0 else {
        throw JournalError.invalidPumpTransition
      }
    case .pump(let amount, let duration):
      if let amount, amount.value <= 0 { throw JournalError.invalidPumpTransition }
      let error = CorrectionValidator.validateTimes(
        .pump(end: event.date, amount: amount, duration: duration),
        excluding: event.id, timeline: timeline, now: now())
      if let error { throw JournalError.invalidCorrection(error) }
    case .stopUndone(let id):
      guard let open = timeline.undoReplacement(stopID: id),
        CorrectionValidator.validate(
          entryID: open.id, replacement: open.value, timeline: timeline, now: now()) == nil
      else { throw JournalError.invalidStopUndo }
    default: break
    }

    try write(event, projecting: [event], at: offset, repairingTail: offset < bytes.count)
  }

  /// Stops only the sessions observed by the caller. A torn final line never commits half a pair.
  public func stopObserved(nursingID: UUID?, pumpID: UUID?, at date: Date) throws -> [CareEvent] {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let (events, offset) = try Self.replay(bytes)
    let summary = Summary(events: events)
    var stops: [CareEvent] = []
    if let open = summary.openNursing, open.id == nursingID {
      guard date >= open.date else { throw JournalError.invalidNursingTransition }
      stops.append(CareEvent(date: date, kind: .nursingStop(startID: open.id)))
    }
    if let open = summary.openPump, open.id == pumpID {
      guard date >= open.date else { throw JournalError.invalidPumpTransition }
      stops.append(CareEvent(date: date, kind: .pumpStop(startID: open.id)))
    }
    if stops.count == 2, let nursingID, let pumpID {
      let pair = TimersStopped(
        date: date, nursingStartID: nursingID, pumpStartID: pumpID,
        nursingStopID: stops[0].id, pumpStopID: stops[1].id)
      try write(pair, projecting: stops, at: offset, repairingTail: offset < bytes.count)
    } else if let stop = stops.first {
      try write(stop, projecting: stops, at: offset, repairingTail: offset < bytes.count)
    }
    return stops
  }

  private func write(
    _ record: some Encodable, projecting events: [CareEvent], at offset: Int, repairingTail: Bool
  ) throws {
    #if DEBUG && targetEnvironment(simulator)
      if syntheticFault == .firstDiaper, case .diaper? = events.first?.kind {
        syntheticFault = nil
        throw CocoaError(.fileWriteOutOfSpace)
      }
    #endif
    var line = try JSONEncoder().encode(record)
    line.append(0x0A)
    let writer = try FileHandle(forWritingTo: url)
    defer { try? writer.close() }
    if repairingTail {
      try writer.truncate(atOffset: UInt64(offset))
    }
    try writer.seek(toOffset: UInt64(offset))
    try writer.write(contentsOf: line)
    try writer.synchronize()

    let stored = try readBack(url, UInt64(offset))
    guard stored == line, (try? Self.replay(stored).events) == events else {
      throw JournalError.verificationFailed
    }
  }

  private static func readSuffix(url: URL, offset: UInt64) throws -> Data {
    let reader = try FileHandle(forReadingFrom: url)
    defer { try? reader.close() }
    try reader.seek(toOffset: offset)
    return try reader.readToEnd() ?? Data()
  }

  private static func replay(_ data: Data) throws -> (events: [CareEvent], offset: Int) {
    let decoder = JSONDecoder()
    var events: [CareEvent] = []
    var start = data.startIndex
    for end in data.indices where data[end] == 0x0A {
      let line = data[start..<end]
      if let event = try? decoder.decode(CareEvent.self, from: line) {
        events.append(event)
      } else {
        events += try decoder.decode(TimersStopped.self, from: line).stops
      }
      start = end + 1
    }
    return (events, start)
  }

  private func prepareFile() throws {
    guard url.isFileURL else { throw JournalError.invalidLocation }
    let manager = FileManager.default
    let directory = url.deletingLastPathComponent()
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard
      try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        == .typeDirectory
    else { throw JournalError.invalidLocation }

    #if canImport(Darwin)
      let existing = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
      if existing.isExcludedFromBackup == true {
        var backupDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try backupDirectory.setResourceValues(values)
        backupDirectory.removeAllCachedResourceValues()
        guard
          try backupDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            .isExcludedFromBackup != true
        else { throw JournalError.protectionUnavailable }
      }
    #endif

    if !manager.fileExists(atPath: url.path) {
      #if os(iOS)
        try Data().write(
          to: url,
          options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
      #else
        try Data().write(to: url, options: .withoutOverwriting)
      #endif
    }
    let attributes = try manager.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw JournalError.invalidLocation
    }
    #if os(iOS)
      #if targetEnvironment(simulator)
        // Simulators without a keybag may omit the protection attribute.
        if attributes[.protectionKey] == nil { return }
      #endif
      guard
        attributes[.protectionKey] as? FileProtectionType
          == .completeUntilFirstUserAuthentication
      else { throw JournalError.protectionUnavailable }
    #endif
  }
}
