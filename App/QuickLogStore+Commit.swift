import Core
import Foundation

enum BackupStoreError: Error { case notReady }

struct RestoredSnapshot: Sendable {
  let events: [CareEvent]
  let timeline: Timeline
  let summary: Summary

  init(_ events: [CareEvent]) {
    self.events = events
    timeline = Timeline(events: events)
    summary = Summary(timeline: timeline)
  }
}

extension QuickLogStore {
  enum Phase {
    case unloaded, working, ready, unavailable
  }

  enum Banner: Equatable {
    case saved(CareEvent)
    case failed(CareEvent)
    case rejected(String)
    case staleStop(String)
    case alreadyStopped(by: String, at: Date)  // swiftlint:disable:this identifier_name
    case alreadySaved
    case unreadable
  }

  enum Source {
    case local(Journal)
    case practice(SyncSession)
  }

  var lastMilkType: MilkType? { summary?.lastMilkType }

  func save(_ kind: CareEvent.Kind, at date: Date = Date()) async -> Bool {
    await save(
      CareEvent(date: CareLog.eventDate(date, for: kind, in: sharingSourceJournal), kind: kind))
  }

  func saveBottle(amount: Volume?, milk: MilkType?, at date: Date, id: UUID) async -> Bool {
    await save(CareEvent(id: id, date: date, kind: .bottle(amount: amount, milk: milk)))
  }

  func undo() async -> Bool {
    guard let undoEntry else { return false }
    return await correct(undoEntry.id, replacement: undoEntry.value)
  }

  func backup(volumeUnit: VolumeUnit, growthUnits: GrowthUnits) async throws -> Backup {
    try await Self.readBackup(
      journal: sharingSourceJournal, volumeUnit: volumeUnit, growthUnits: growthUnits)
  }

  func previewImport(_ file: HuckleberryFile) async throws -> HuckleberryPreview {
    try await sharingSourceJournal.previewImport(file)
  }

  func pumpAmountTarget(for entryID: UUID) -> UUID? {
    timeline.pumpAmountTarget(for: entryID)
  }

  typealias JournalWrite =
    @MainActor (Journal, SnapshotPublisher) async throws -> (Int, RestoredSnapshot?)

  func restore(_ backup: Backup, defaults: UserDefaults = .standard) async throws -> Int {
    @MainActor func write(
      _ journal: Journal, _ publisher: SnapshotPublisher
    ) async throws -> (Int, RestoredSnapshot?) {
      let count = try await Self.restore(backup.events, journal: journal)
      defaults.set(backup.volumeUnit.rawValue, forKey: "bottleVolumeUnit")
      defaults.set(backup.growthUnits.rawValue, forKey: "growthUnits")
      return await Self.snapshotAfterWrite(count, journal: journal, publisher: publisher)
    }
    return try await updateJournal(write)
  }

  func confirmImport(_ preview: HuckleberryPreview) async throws -> Int {
    try await updateJournal { try await Self.confirmImport(preview, journal: $0, publisher: $1) }
  }

  func validation(for id: UUID, replacement: Entry?) -> String? {
    CorrectionValidator.validate(
      entryID: id, replacement: replacement, events: events, now: Date()
    ).map(Self.message)
  }

  func radialRejection(for draft: CareEvent, now: Date) -> String? {
    guard
      let rejection = CorrectionValidator.shortcutError(for: draft, timeline: timeline, now: now)
    else { return nil }
    guard let boundary = rejection.boundary else { return Self.message(for: rejection.error) }
    let time = boundary.formatted(date: .omitted, time: .shortened)
    switch rejection.error {
    case .overlapsNursing: return "Overlaps the \(time) feed"
    case .overlapsPump: return "Overlaps the \(time) pump session"
    case .endBeforeStart:
      if case .nursingStop(let id) = draft.kind, lastSwitchDate(for: id) == boundary {
        return "Choose a time after the \(time) side switch"
      }
      return "Choose a time after the \(time) start"
    default: return Self.message(for: rejection.error)
    }
  }

  private func lastSwitchDate(for id: UUID) -> Date? {
    timeline.nursingSwitches(for: id).last?.date
  }

  func logSessionIssue(
    for entry: Entry, through: Date? = nil, now: Date
  ) -> SessionTimeValidation? {
    CorrectionValidator.logSessionIssue(entry, through: through, timeline: timeline, now: now)
  }

  static func message(for error: CorrectionError) -> String {
    switch error {
    case .endBeforeStart: "The session can't end before it starts."
    case .inFuture: "Choose a time that isn't in the future."
    case .overlapsNursing: "This feed overlaps another nursing session."
    case .overlapsPump: "This pump overlaps another pumping session."
    case .unknownEntry: "This entry couldn't be found."
    case .kindMismatch: "This entry can't change to that kind."
    case .invalidGrowth: "Enter at least one measurement. Each value must be greater than zero."
    case .invalidNote: "Enter a note of 1 to \(NoteText.maxLength) characters."
    case .entryChanged: "This entry changed. Reopen it to see the latest details."
    }
  }

  static func readBackup(
    journal: isolated Journal, volumeUnit: VolumeUnit, growthUnits: GrowthUnits
  ) throws -> Backup {
    try Backup(
      events: journal.eventsForBackup(), volumeUnit: volumeUnit, growthUnits: growthUnits)
  }

  static func restore(
    _ events: [CareEvent], journal: isolated Journal
  ) throws -> Int {
    try requirePreparedJournal(journal)
    return try journal.restore(events)
  }

  static func confirmImport(
    _ preview: HuckleberryPreview, journal: isolated Journal, publisher: SnapshotPublisher
  ) throws -> (Int, RestoredSnapshot?) {
    try requirePreparedJournal(journal)
    let count = try journal.confirmImport(preview)
    return snapshotAfterWrite(count, journal: journal, publisher: publisher)
  }

  private static func requirePreparedJournal(_ journal: isolated Journal) throws {
    try CareJournal.prepareForEdits(journal)
  }

  static func snapshotAfterWrite(
    _ count: Int, journal: isolated Journal, publisher: SnapshotPublisher
  ) -> (Int, RestoredSnapshot?) {
    // A later reload failure must not turn a verified write into a failed write.
    guard let snapshot = try? RestoredSnapshot(journal.load()) else { return (count, nil) }
    publisher.publish(snapshot.summary)
    if journal === CareJournal.shared { publisher.publishTimers(snapshot.events) }
    return (count, snapshot)
  }

  static func snapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?,
    pairedStops: [UUID: CareEvent] = [:]
  ) throws -> [CareEvent] {
    // One synchronized replay for the batch; publish only from this journal turn.
    let events = try journal.load(recovering: pending.first)
    for event in pending.dropFirst()
    where events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    for start in pending {
      if let stop = pairedStops[start.id] {
        _ = try pastFeedPresent(start: start, stop: stop, in: events)
      }
    }
    if pending.isEmpty || pending.contains(where: events.contains) {
      publisher?.publish(events)
      if journal === CareJournal.shared { publisher?.publishTimers(events) }
    }
    return events
  }

  static func commitPastFeed(
    start: CareEvent, stop: CareEvent, recovering: Bool = false, journal: isolated Journal,
    publisher: SnapshotPublisher
  ) throws -> (CommitResult, RestoredSnapshot?) {
    try requirePreparedJournal(journal)
    if recovering {
      let events = try journal.load(recovering: start)
      if try pastFeedPresent(start: start, stop: stop, in: events) {
        let snapshot = RestoredSnapshot(events)
        publisher.publish(snapshot.summary)
        if journal === CareJournal.shared { publisher.publishTimers(events) }
        return (.saved, snapshot)
      }
    }
    do {
      try journal.appendPastFeed(start: start, stop: stop)
    } catch JournalError.invalidCorrection(let error) {
      return (.invalidEntry(error), nil)
    }
    return (.saved, snapshotAfterWrite(2, journal: journal, publisher: publisher).1)
  }

  private nonisolated static func pastFeedPresent(
    start: CareEvent, stop: CareEvent, in events: [CareEvent]
  ) throws -> Bool {
    let storedStart = events.first { $0.id == start.id }
    let storedStop = events.first { $0.id == stop.id }
    if storedStart == nil && storedStop == nil { return false }
    guard storedStart == start, storedStop == stop else { throw JournalError.verificationFailed }
    return true
  }

  convenience init(journal: Journal, publisher: SnapshotPublisher = .live) {
    self.init(source: .local(journal), widgetPublisher: publisher)
  }

  convenience init(session: SyncSession) {
    self.init(source: .practice(session), widgetPublisher: .live)
  }

  var syncEnabled: Bool { session != nil }

  func attribution(for entryID: UUID) -> String? {
    session?.attribution(for: events.first { $0.id == entryID }?.by)
  }

  func endedAttribution(for entryID: UUID) -> String? {
    session?.attribution(for: timeline.session(entryID)?.endedBy)
  }

  func closedSessionBanner(_ result: CommitResult) -> Banner? {
    guard case .alreadyStopped(let author, let end) = result else { return nil }
    return session?.attribution(for: author).map { .alreadyStopped(by: $0, at: end) }
  }

  func staleStopMessage(for startID: UUID) -> String {
    guard let value = entries.first(where: { $0.id == startID })?.value else {
      return "This session is no longer running."
    }
    let end: Date?
    switch value {
    case .nursing(_, let date, _): end = date
    case .pump(let date, _, _): end = date
    default: end = nil
    }
    guard let end else { return "The running session changed. Check Timeline." }
    return "Already stopped at \(end.formatted(date: .omitted, time: .shortened))."
  }

  func syncStatus(for entryID: UUID) -> SyncStatus? {
    guard syncEnabled else { return nil }
    let related = Timeline.observedIDs(for: entryID, in: events)
    return outboundStatus(for: related.isEmpty ? [entryID] : related)
  }

  private var pendingForDisplay: Set<UUID> {
    let known = verifiedForSync.filter { syncState?.status(for: $0) != .synced }
    return known.union(syncState?.pendingIDs ?? [])
  }

  var pendingSyncCount: Int { pendingForDisplay.count }

  var aggregateSyncStatus: SyncStatus? {
    guard syncEnabled, syncState != nil || catchUpFailed else { return nil }
    return outboundStatus(for: pendingForDisplay)
  }

  private func outboundStatus(for ids: some Sequence<UUID>) -> SyncStatus {
    var status = SyncStatus.synced
    for id in ids {
      switch syncState?.status(for: id) ?? .waiting {
      case .failed: return .failed
      case .waiting: status = .waiting
      case .synced: break
      }
    }
    return status
  }

  func retrySync() async {
    queueSync()
    await syncTask?.value
  }

  func queueSync() {
    guard let session else { return }
    // Freeze eligibility before yielding. A later append may land but fail its read-back.
    let eligible = verifiedForSync
    let previous = syncTask
    syncTask = Task {
      await previous?.value
      do {
        let state = try await session.synchronize(only: eligible)
        syncState = state
        verifiedForSync = verifiedForSync.filter { state.status(for: $0) != .synced }
        catchUpFailed = state.catchUpFailed
        // Only practice sessions sync. Their merged events stay out of the shared widget.
        project(try await session.journal.load())
      } catch {
        catchUpFailed = true
      }
    }
  }

  func commit(
    _ event: CareEvent, expecting entry: Entry?, journal: Journal,
    publisher: SnapshotPublisher
  ) async -> CommitResult {
    #if DEBUG && targetEnvironment(simulator)
      if let qaBeforeNursingStop, case .nursingStop(let startID) = event.kind {
        self.qaBeforeNursingStop = nil
        do {
          try await qaBeforeNursingStop(startID)
        } catch {
          return .notConfirmed
        }
      }
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return .notConfirmed
      }
    #endif
    return await CareLog.commit(event, expecting: entry, journal: journal, publisher: publisher)
  }

  static func recover(
    _ event: CareEvent, after anchor: UUID?, expecting value: Entry?,
    journal: isolated Journal, publisher: SnapshotPublisher
  ) async throws -> ([CareEvent], CommitResult?) {
    let events = try CareLog.load(journal: journal, recovering: event, publisher: publisher)
    if events.contains(event) { return (events, nil) }
    let next = anchor.flatMap { id in events.lastIndex { $0.id == id } }.map { $0 + 1 } ?? 0
    let amountOwner: UUID?
    if case .pumpAmount(let target, _) = event.kind {
      if case .pumpStop(let startID) = events.first(where: { $0.id == target })?.kind {
        amountOwner = startID
      } else {
        amountOwner = target
      }
    } else {
      amountOwner = nil
    }
    if events[next...].contains(where: {
      overtakes($0.kind, pending: event.kind, amountOwner: amountOwner)
    }) {
      if case .correction = event.kind { return (events, .invalidEntry(.entryChanged)) }
      switch event.kind {
      case .nursingStop(let id), .pumpStop(let id):
        if let session = Timeline(events: events).session(id), let end = session.end {
          return (events, .alreadyStopped(by: session.endedBy, at: end))
        }
      default: break
      }
      return (events, .feedChanged)
    }
    // Keep stale checks and append on the journal actor, including Shortcut writes.
    return (
      events,
      await CareLog.commit(event, expecting: value, journal: journal, publisher: publisher)
    )
  }

  private nonisolated static func overtakes(
    _ newer: CareEvent.Kind, pending: CareEvent.Kind, amountOwner: UUID?
  ) -> Bool {
    switch (pending, newer) {
    case (.pumpAmount, .correction(let id, _, _)): id == amountOwner
    case (.nursingStart, .nursingStart), (.pumpStart, .pumpStart): true
    case (.nursingSwitch(let id, _), .nursingSwitch(let other, _)),
      (.nursingSwitch(let id, _), .nursingStop(let other)),
      (.nursingStop(let id), .nursingSwitch(let other, _)),
      (.nursingStop(let id), .nursingStop(let other)),
      (.pumpStop(let id), .pumpStop(let other)),
      (.pumpAmount(let id, _), .pumpAmount(let other, _)),
      (.correction(let id, _, _), .correction(let other, _, _)),
      (.nursingSwitch(let id, _), .correction(let other, _, _)),
      (.nursingStop(let id), .correction(let other, _, _)),
      (.pumpStop(let id), .correction(let other, _, _)):
      id == other
    default: false
    }
  }
}
