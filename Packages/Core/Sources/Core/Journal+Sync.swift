import Foundation

/// One bucket per input line: `appended + unknownKept + duplicates + conflicts + rejected`.
public struct MergeResult: Equatable, Sendable {
  public var appended = 0
  public var unknownKept = 0
  public var duplicates = 0
  public var conflicts = 0
  public var rejected = 0

  public init(
    appended: Int = 0, unknownKept: Int = 0, duplicates: Int = 0, conflicts: Int = 0,
    rejected: Int = 0
  ) {
    self.appended = appended
    self.unknownKept = unknownKept
    self.duplicates = duplicates
    self.conflicts = conflicts
    self.rejected = rejected
  }
}

/// Envelope fields read without decoding the event.
private struct Header: Decodable {
  enum CodingKeys: String, CodingKey {
    case version = "v"
    case id, hlc
  }

  let version: Int?
  let id: String?
  let hlc: [Int64]?

  var stamp: CareEvent.HLC? {
    guard let hlc, hlc.count == 2, hlc.allSatisfy({ $0 >= 0 }) else { return nil }
    return CareEvent.HLC(wall: hlc[0], counter: hlc[1])
  }
}

/// Sync groundwork (sync-design §2.1, §3.1, §3.2). Sync state lives beside the journal.
extension Journal {
  // A linked practice file could alias the real log or its sync state.
  func checkPracticeFiles(in directory: URL) throws {
    let manager = FileManager.default
    for name in [url.lastPathComponent, "sync-state.json", "confirmed-ids.json"] {
      let path = directory.appendingPathComponent(name).path
      guard manager.fileExists(atPath: path) else { continue }
      let attributes = try manager.attributesOfItem(atPath: path)
      guard attributes[.type] as? FileAttributeType == .typeRegular,
        (attributes[.referenceCount] as? NSNumber)?.intValue == 1
      else { throw JournalError.invalidLocation }
    }
  }

  typealias HLC = CareEvent.HLC

  static let upgradeCopyPrefix = "v1-history-"
  static let upgradeCopyLifetimeMs: Int64 = 7 * 24 * 60 * 60 * 1000

  /// IDs, clock and counters only. `conflicts` holds IDs so a re-delivered line counts once.
  struct SyncState: Codable, Equatable {
    var wall: Int64 = 0
    var counter: Int64 = 0
    var conflicts: [String] = []

    var clock: HLC { HLC(wall: wall, counter: counter) }
  }

  private enum Known: Equatable {
    case event(CareEvent, HLC)
    case opaque(NSDictionary)
  }

  private struct Remote {
    let id: UUID
    let stamp: HLC
    let value: Known
  }

  struct Stamped {
    let events: [CareEvent]
    let clock: HybridClock
    let state: SyncState?
  }

  private var directory: URL { url.deletingLastPathComponent() }
  private var stateURL: URL { directory.appendingPathComponent("sync-state.json") }
  private var confirmedURL: URL { directory.appendingPathComponent("confirmed-ids.json") }
  private var nowMs: Int64 { CareEvent.milliseconds(now()) ?? 0 }

  // MARK: Clock

  /// Local events get §3.2 stamps. Checkpoint only after the verified write.
  func stamp(_ events: [CareEvent], history: Replay) -> Stamped {
    // An unreadable state file must not block a local save; the journal still bounds the clock.
    let state = try? readState()
    var clock = clock(for: history, state: state)
    let now = nowMs
    return Stamped(
      events: events.map { $0.stamped(clock.tick(nowMs: now)) }, clock: clock, state: state)
  }

  /// A failure here leaves the save true: reopening recovers the clock from the journal.
  func checkpoint(_ stamped: Stamped) {
    guard var state = stamped.state, state.clock != stamped.clock.last else { return }
    (state.wall, state.counter) = (stamped.clock.last.wall, stamped.clock.last.counter)
    try? save(state)
  }

  /// max(persisted, newest non-quarantined stamp in the journal): a crash between the journal
  /// write and the checkpoint never moves time back.
  private func clock(for history: Replay, state: SyncState?) -> HybridClock {
    let now = nowMs
    var last = state?.clock ?? HLC(wall: 0, counter: 0)
    for line in history.lines {
      let stamps = line.events?.map(\.hlc) ?? [Self.header(line.bytes)?.stamp].compactMap { $0 }
      for stamp in stamps where !HybridClock.isQuarantined(stamp, nowMs: now) {
        last = max(last, stamp)
      }
    }
    return HybridClock(last: last)
  }

  private func readState() throws -> SyncState {
    guard FileManager.default.fileExists(atPath: stateURL.path) else { return SyncState() }
    return try JSONDecoder().decode(SyncState.self, from: Data(contentsOf: stateURL))
  }

  private func save(_ state: SyncState) throws {
    try staged.replace(stateURL, with: Self.canonical(state))
  }

  public func integrityConflictCount() throws -> Int {
    try prepareFile()
    return try readState().conflicts.count
  }

  // MARK: Merge

  /// §3.1. Keep accepted remote lines verbatim.
  public func merge(_ lines: [String]) throws -> MergeResult {
    try mergeRecords(lines).result
  }

  func mergeConfirmed(_ lines: [String]) throws -> (matching: [UUID], conflictCount: Int) {
    let merged = try mergeRecords(lines)
    try markConfirmed(merged.matching)
    guard merged.result.rejected == 0 else { throw JournalError.corrupted }
    return (merged.matching, merged.conflicts.count)
  }

  struct MergedRecords {
    var result = MergeResult()
    var matching: [UUID] = []
    var conflicts = Set<UUID>()
    var stamp: HLC { clock.last }
    fileprivate var lines = Data()
    fileprivate var events: [CareEvent] = []
    fileprivate var clock: HybridClock
  }

  typealias PendingLine = (id: UUID, line: String)

  /// - Parameter local: Written in the same step, stamped after everything that arrived.
  func mergeRecords(
    _ lines: [String], scoped: Bool = false, adding local: [CareEvent] = []
  ) throws -> MergedRecords {
    try prepareFile()
    let bytes = try scoped ? verifiedJournalBytes() : Data(contentsOf: url)
    let history = try Self.replay(bytes)
    let state = try readState()
    var merged = sort(lines, into: history, clock: clock(for: history, state: state))
    for event in local {
      let event = event.stamped(merged.clock.tick(nowMs: nowMs))
      merged.events.append(event)
      merged.lines.append(try Self.line(for: event) + [0x0A])
    }
    if !merged.lines.isEmpty {
      try commit(
        merged.lines, decodingTo: merged.events, after: bytes, at: history.offset,
        atomically: true)
    }
    var next = state
    (next.wall, next.counter) = (merged.stamp.wall, merged.stamp.counter)
    if !scoped, !merged.conflicts.isEmpty {
      next.conflicts = Set(state.conflicts)
        .union(merged.conflicts.map { $0.uuidString.lowercased() }).sorted()
    }
    if next != state { try save(next) }
    return merged
  }

  private func sort(
    _ lines: [String], into history: Replay, clock: HybridClock
  ) -> MergedRecords {
    var merged = MergedRecords(clock: clock)
    var known = Dictionary(
      history.lines.flatMap(Self.known), uniquingKeysWith: { first, _ in first })
    for line in lines {
      guard let record = Self.remote(line) else {
        merged.result.rejected += 1
        continue
      }
      if let first = known[record.id] {
        if first == record.value {
          merged.result.duplicates += 1
          merged.matching.append(record.id)
        } else {
          merged.result.conflicts += 1
          merged.conflicts.insert(record.id)
        }
        continue
      }
      known[record.id] = record.value
      merged.matching.append(record.id)
      merged.lines.append(contentsOf: line.utf8)
      merged.lines.append(0x0A)
      merged.clock.receive(record.stamp, nowMs: nowMs)
      if case .event(let event, _) = record.value {
        merged.events.append(event)
        merged.result.appended += 1
      } else {
        merged.result.unknownKept += 1
      }
    }
    return merged
  }

  /// One physical line, at most 4096 bytes, replay-valid, `v == 2`, lowercase ID, well-formed HLC.
  private static func remote(_ line: String) -> Remote? {
    let bytes = Data(line.utf8)
    guard !bytes.contains(0x0A), !bytes.contains(0x0D), let header = header(bytes),
      header.version == 2, let text = header.id, let id = UUID(uuidString: text),
      id.uuidString.lowercased() == text, let stamp = header.stamp,
      let record = try? classify(bytes)
    else { return nil }
    if let events = record.events {
      guard events.count == 1, let event = events.first, event.id == id else { return nil }
      return Remote(id: id, stamp: stamp, value: .event(event, stamp))
    }
    guard let object = try? JSONSerialization.jsonObject(with: bytes) as? NSDictionary else {
      return nil
    }
    return Remote(id: id, stamp: stamp, value: .opaque(object))
  }

  private static func known(_ line: Line) -> [(UUID, Known)] {
    if let events = line.events { return events.map { ($0.id, .event($0, $0.hlc)) } }
    guard let id = header(line.bytes)?.id.flatMap(UUID.init(uuidString:)),
      let object = try? JSONSerialization.jsonObject(with: line.bytes) as? NSDictionary
    else { return [] }
    return [(id, .opaque(object))]
  }

  private static func header(_ bytes: Data) -> Header? {
    try? JSONDecoder().decode(Header.self, from: bytes)
  }

  static func remoteID(_ line: String) -> UUID? { remote(line)?.id }

  func seedPracticeIfEmpty(_ lines: [String]) throws {
    try prepareFile()
    if try Data(contentsOf: url).isEmpty { _ = try merge(lines) }
  }

  /// Never re-encode uploaded records: an opaque v2 event must round-trip byte for byte.
  func pendingLines(only eligible: Set<UUID>?) throws -> [(id: UUID, line: String)] {
    try prepareFile()
    let history = try Self.replay(Data(contentsOf: url))
    return try Self.pendingLines(in: history, excluding: confirmedIDs(), only: eligible)
  }

  static func pendingLines(
    in history: Replay, excluding: Set<UUID>, only eligible: Set<UUID>?, author: UUID? = nil
  ) throws -> [PendingLine] {
    struct Authorship: Decodable { let by: UUID? }  // swiftlint:disable:this identifier_name
    var skip = excluding
    return try history.lines.compactMap { record in
      guard let line = String(data: record.bytes, encoding: .utf8), let id = Self.remoteID(line)
      else { throw JournalError.corrupted }
      guard eligible?.contains(id) != false, skip.insert(id).inserted else { return nil }
      if let author, (try? JSONDecoder().decode(Authorship.self, from: record.bytes).by) != author {
        return nil
      }
      return (id, line)
    }
  }

  func syncSnapshot(failed: Set<UUID>, catchUpFailed: Bool) throws -> SyncStateSnapshot {
    let pending = try Set(pendingIDs())
    return try SyncStateSnapshot(
      confirmed: confirmedIDs(), failed: failed, pendingIDs: pending,
      catchUpFailed: catchUpFailed)
  }

  // MARK: Upgrade

  /// §2.1 at sync opt-in, before other writes. No `await` between read and swap, so no append
  /// lands mid-upgrade. Keeps the old file as a protected copy for a week (#278 choice B).
  @discardableResult
  public func upgradeToV2() throws -> Bool {
    try upgradeToV2(using: staged)
  }

  @discardableResult
  func upgradeToV2(using write: StagedWrite) throws -> Bool {
    try prepareFile()
    let history = try Self.replay(Data(contentsOf: url))
    guard history.lines.contains(where: \.legacy) else { return false }
    var upgraded = Data()
    for line in history.lines {
      if line.legacy, let events = line.events {
        for event in events {
          upgraded.append(try Self.line(for: event))
          upgraded.append(0x0A)
        }
      } else {
        upgraded.append(line.bytes)
        upgraded.append(0x0A)
      }
    }
    let check = try Self.replay(upgraded)
    guard check.events.map(\.id) == history.events.map(\.id), check.skipped == history.skipped,
      !check.lines.contains(where: \.legacy)
    else { throw JournalError.verificationFailed }
    try write.replace(url, with: upgraded, keepingOriginalAs: "\(Self.upgradeCopyPrefix)\(nowMs)")
    return true
  }

  /// Best effort on every open. Unparseable or far-future stamps never extend the week.
  func removeExpiredUpgradeCopies(in directory: URL) {
    let manager = FileManager.default
    for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] {
      guard
        let prefix = [Self.upgradeCopyPrefix, Self.growthCopyPrefix].first(where: name.hasPrefix),
        !isFreshUpgradeCopy(name.dropFirst(prefix.count))
      else { continue }
      try? manager.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  private func isFreshUpgradeCopy(_ suffix: Substring) -> Bool {
    guard let stamp = Int64(suffix) else { return false }
    let (age, overflow) = nowMs.subtractingReportingOverflow(stamp)
    return !overflow && age.magnitude < UInt64(Self.upgradeCopyLifetimeMs)
  }

  // MARK: Confirmed IDs

  /// Server-confirmed IDs (idea 10 marks them).
  public func markConfirmed(_ ids: [UUID]) throws {
    try prepareFile()
    let current = try confirmedIDs()
    let next = current.union(ids)
    guard next != current else { return }
    try staged.replace(
      confirmedURL, with: Self.canonical(next.map { $0.uuidString.lowercased() }.sorted()))
  }

  /// Journal IDs in file order, opaque lines included, minus confirmed.
  public func pendingIDs() throws -> [UUID] {
    try prepareFile()
    let history = try Self.replay(Data(contentsOf: url))
    var skip = try confirmedIDs()
    return history.lines.flatMap { Self.known($0).map(\.0) }.filter { skip.insert($0).inserted }
  }

  private func confirmedIDs() throws -> Set<UUID> {
    guard FileManager.default.fileExists(atPath: confirmedURL.path) else { return [] }
    let stored = try JSONDecoder().decode([String].self, from: Data(contentsOf: confirmedURL))
    return try Set(
      stored.map {
        guard let id = UUID(uuidString: $0) else { throw JournalError.corrupted }
        return id
      })
  }

  private static func canonical(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(value)
  }
}
