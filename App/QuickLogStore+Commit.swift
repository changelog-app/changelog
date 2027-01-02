import Core
import Foundation

enum BackupStoreError: Error { case notReady }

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
      let count = try await Self.restore(backup, journal: journal)
      defaults.set(backup.volumeUnit.rawValue, forKey: "bottleVolumeUnit")
      defaults.set(backup.growthUnits.rawValue, forKey: "growthUnits")
      return await Self.snapshotAfterWrite(count, journal: journal, publisher: publisher)
    }
    let count = try await updateJournal(write)
    await loadBirthDetails()
    AppReports.shared.use(.backup)
    return count
  }

  func confirmImport(_ preview: HuckleberryPreview) async throws -> Int {
    try await updateJournal { try await Self.confirmImport(preview, journal: $0, publisher: $1) }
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

  static func message(for error: CorrectionError, pumpLength: TimeInterval? = nil) -> String {
    switch error {
    case .inFuture where pumpLength != nil:
      "A pump can't end in the future. Start earlier or shorten the duration."
    case .endBeforeStart: "The session can't end before it starts."
    case .inFuture: "Choose a time that isn't in the future."
    case .overlapsNursing: "This feed overlaps another nursing session."
    case .overlapsPump: "This pump overlaps another pumping session."
    case .unknownEntry: "This entry couldn't be found."
    case .kindMismatch: "This entry can't change to that kind."
    case .invalidGrowth: "Enter at least one measurement. Each value must be greater than zero."
    case .invalidNote: "Enter a note of 1 to \(NoteText.maxLength) characters."
    case .entryChanged: "This entry changed. Reopen it to see the latest details."
    case .nursingSplitStart: "Start earlier to keep at least 10 seconds on the first side."
    case .nursingSplitEnd: "End later to keep at least 10 seconds on the last side."
    }
  }

  static func readBackup(
    journal: isolated Journal, volumeUnit: VolumeUnit, growthUnits: GrowthUnits
  ) throws -> Backup {
    try Backup(
      events: journal.eventsForBackup(), volumeUnit: volumeUnit, growthUnits: growthUnits,
      birthDetails: journal.birthDetails().details)
  }

  static func restore(
    _ backup: Backup, journal: isolated Journal
  ) throws -> Int {
    try prepareForMerge(journal)
    let count = try journal.restore(backup.events)
    try journal.restoreBirthDetails(backup.birthDetails)
    return count
  }

  static func confirmImport(
    _ preview: HuckleberryPreview, journal: isolated Journal, publisher: SnapshotPublisher
  ) throws -> (Int, RestoredSnapshot?) {
    try prepareForMerge(journal)
    let count = try journal.confirmImport(preview)
    return snapshotAfterWrite(count, journal: journal, publisher: publisher)
  }

  private static func prepareForMerge(_ journal: isolated Journal) throws {
    guard journal === CareJournal.shared, try !journal.hasUpgradedGrowthStorage else { return }
    guard try journal.skippedLineCount() == 0 else { throw JournalError.unsupportedHistory }
    try journal.upgradeGrowthStorage()
  }

  static func snapshotAfterWrite(
    _ count: Int, journal: isolated Journal, publisher: SnapshotPublisher
  ) -> (Int, RestoredSnapshot?) {
    // A later reload failure must not turn a verified write into a failed write.
    let read = Report.attempt(.readJournal) { try journal.loadWithNewerEntries() }
    guard let history = read else { return (count, nil) }
    let snapshot = RestoredSnapshot(history, journal: journal)
    Report.timed(.handToWidgets) {
      publisher.publish(snapshot)
      if journal === CareJournal.shared { publisher.publishTimers(history.events) }
    }
    return (count, snapshot)
  }

  static func snapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?,
    pairedStops: [UUID: CareEvent] = [:]
  ) throws -> RestoredSnapshot {
    // One synchronized replay for the batch; publish only from this journal turn.
    let history = try journal.loadWithNewerEntries(recovering: pending.first)
    let events = history.events
    for event in pending.dropFirst()
    where events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    for start in pending {
      if let stop = pairedStops[start.id] {
        _ = try pastFeedPresent(start: start, stop: stop, in: events)
      }
    }
    let snapshot = RestoredSnapshot(history, journal: journal)
    if pending.contains(where: snapshot.timeline.isUnsaid) { Report.hush() }
    if pending.isEmpty || pending.contains(where: events.contains) {
      publisher?.publish(snapshot)
      if journal === CareJournal.shared { publisher?.publishTimers(events) }
    }
    return snapshot
  }

  static func commitPastFeed(
    start: CareEvent, stop: CareEvent, recovering: Bool = false, journal: isolated Journal,
    publisher: SnapshotPublisher
  ) throws -> (CommitResult, RestoredSnapshot?) {
    try CareJournal.prepareForEdits(journal)
    if recovering {
      let history = try journal.loadWithNewerEntries(recovering: start)
      if try pastFeedPresent(start: start, stop: stop, in: history.events) {
        let snapshot = RestoredSnapshot(history, journal: journal)
        publisher.publish(snapshot)
        if journal === CareJournal.shared { publisher.publishTimers(history.events) }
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
    guard let end else { return "The running session changed. Check Today." }
    return "Already stopped at \(end.formatted(date: .omitted, time: .shortened))."
  }

  func syncStatus(for entryID: UUID) -> SyncStatus? {
    guard syncEnabled, session != nil || !isRunning(entryID) else { return nil }
    let related = observedIDs[entryID] ?? []
    if session == nil, let syncState {
      let pending = pendingForDisplay
      let eligible = related.filter {
        syncState.status(for: $0) != .waiting || pending.contains($0)
      }
      return eligible.isEmpty ? nil : outboundStatus(for: eligible)
    }
    return outboundStatus(for: related.isEmpty ? [entryID] : related)
  }

  var pendingForDisplay: Set<UUID> {
    var known = verifiedForSync.filter { syncState?.status(for: $0) != .synced }
    if session == nil, !known.isEmpty {
      for running in timeline.openSessions {
        known.subtract(observedIDs[running.id] ?? [])
      }
    }
    return known.union(syncState?.pendingIDs ?? [])
  }

  /// A running timer uploads once it's stopped. Until then it isn't waiting.
  private func isRunning(_ entryID: UUID) -> Bool {
    timeline.session(entryID).map { $0.end == nil } ?? false
  }

  var pendingSyncCount: Int {
    let pending = pendingForDisplay
    return session == nil ? Timeline.entryCount(of: pending, in: events) : pending.count
  }

  var aggregateSyncStatus: SyncStatus? {
    guard syncEnabled, syncState != nil || catchUpFailed else { return nil }
    if session == nil, syncState?.aggregate == .failed { return .failed }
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

  func commit(
    _ event: CareEvent, expecting entry: Entry?, journal: Journal,
    publisher: SnapshotPublisher, removalWrite: RemovalGeneration.Write? = nil
  ) async -> CareLog.Commit {
    #if DEBUG && targetEnvironment(simulator)
      if let qaBeforeNursingStop, case .nursingStop(let startID) = event.kind {
        self.qaBeforeNursingStop = nil
        do {
          try await qaBeforeNursingStop(startID)
        } catch {
          return (.notConfirmed, nil)
        }
      }
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return (.notConfirmed, nil)
      }
      if qaFailNextStop, case .correction(_, .growth?, _) = event.kind {
        qaFailNextStop = false
        return (.notConfirmed, nil)
      }
    #endif
    return await Self.commitScoped(
      event, expecting: entry, journal: journal, publisher: publisher, removalWrite: removalWrite)
  }

  static func recover(
    _ event: CareEvent, after anchor: UUID?, expecting value: Entry?,
    journal: isolated Journal, publisher: SnapshotPublisher,
    removalWrite: RemovalGeneration.Write? = nil
  ) async throws -> (RestoredSnapshot, CommitResult?) {
    let snapshot = try scopedSnapshot(
      journal: journal, pending: [event], publisher: publisher,
      removalWrite: removalWrite)
    let events = snapshot.history.events
    if events.contains(event) { return (snapshot, nil) }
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
      if case .correction = event.kind { return (snapshot, .invalidEntry(.entryChanged)) }
      switch event.kind {
      case .nursingStop(let id):
        if let session = snapshot.timeline.session(id), let end = session.end {
          return (snapshot, .alreadyStopped(by: session.endedBy, at: end))
        }
      default: break
      }
      return (snapshot, .feedChanged)
    }
    // Keep stale checks and append on the journal actor, including Shortcut writes.
    return (
      snapshot,
      await commitScoped(
        event, expecting: value, journal: journal, publisher: publisher, removalWrite: removalWrite
      ).result
    )
  }

  private nonisolated static func overtakes(
    _ newer: CareEvent.Kind, pending: CareEvent.Kind, amountOwner: UUID?
  ) -> Bool {
    switch (pending, newer) {
    case (.pumpAmount, .correction(let id, _, _)): id == amountOwner
    case (.nursingStart, .nursingStart): true
    case (.nursingSwitch(let id, _), .nursingSwitch(let other, _)),
      (.nursingSwitch(let id, _), .nursingStop(let other)),
      (.nursingStop(let id), .nursingSwitch(let other, _)),
      (.nursingStop(let id), .nursingStop(let other)),
      (.pumpAmount(let id, _), .pumpAmount(let other, _)),
      (.correction(let id, _, _), .correction(let other, _, _)),
      (.nursingSwitch(let id, _), .correction(let other, _, _)),
      (.nursingStop(let id), .correction(let other, _, _)):
      id == other
    default: false
    }
  }
}
