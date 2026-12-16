import Core
import Foundation
import Observation

@MainActor
@Observable
final class QuickLogStore {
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

  private let journal: Journal
  private let publisher: SnapshotPublisher
  let session: SyncSession?
  private(set) var events: [CareEvent] = []
  var syncState: SyncStateSnapshot?
  var catchUpFailed = false
  var verifiedForSync: Set<UUID> = []
  @ObservationIgnored var syncTask: Task<Void, Never>?
  private(set) var timeline = Timeline(events: [])
  private var pendingRemovals: [UUID: TimelineEntry] = [:]
  private var expectedEntries: [UUID: Entry] = [:]
  private var retryAnchors: [UUID: UUID] = [:]
  var confirmedPumpStop: CareEvent?
  var timelinePastPumpPresented = false
  private(set) var resumedNursing = false
  private var removedEntry: TimelineEntry?
  var undoEntry: TimelineEntry? {
    guard let removedEntry,
      !failures.contains(where: {
        if case .correction(let id, .some, _) = $0.kind { return id == removedEntry.id }
        return false
      })
    else { return nil }
    return removedEntry
  }
  var entries: [TimelineEntry] { timeline.entries }
  private(set) var phase: Phase = .unloaded
  private(set) var summary: Summary?
  private(set) var banner: Banner?
  private(set) var resultID: UUID?
  private(set) var failures: [CareEvent] = []
  private(set) var savedCount = 0
  private(set) var failedCount = 0
  #if DEBUG && targetEnvironment(simulator)
    var qaFailNextStop = false
    @ObservationIgnored var qaBeforeNursingStop: (@MainActor (UUID) async throws -> Void)?
  #endif

  var lastMilkType: MilkType? { summary?.lastMilkType }

  func pumpAmountTarget(for entryID: UUID) -> UUID? {
    timeline.pumpAmountTarget(for: entryID)
  }

  enum Source {
    case local(Journal)
    case practice(SyncSession)
  }

  init(source: Source, widgetPublisher: SnapshotPublisher) {
    switch source {
    case .local(let journal):
      self.journal = journal
      publisher = widgetPublisher
      session = nil
    case .practice(let session):
      journal = session.journal
      publisher = SnapshotPublisher(write: { _ in }, reload: {})
      self.session = session
    }
  }

  func refresh() async {
    guard phase != .working else {
      if summary != nil { await retrySync() }
      return
    }
    let pending = failures
    phase = .working
    do {
      try await session?.prepare()
    } catch {
      unavailable()
      return
    }
    guard await load(recovering: pending, publish: summary == nil || !pending.isEmpty) else {
      return
    }
    if let session {
      do {
        syncState = try await session.snapshot()
        verifiedForSync = syncState?.pendingIDs ?? []
      } catch {
        verifiedForSync = Set(events.map(\.id))
        catchUpFailed = true
      }
      verifiedForSync.subtract(pending.map(\.id))
    }
    if banner == .unreadable { show(nil) }
    for event in pending where events.contains(event) {
      confirm(event)
    }
    phase = .ready
    await retrySync()
  }

  func save(_ kind: CareEvent.Kind, at date: Date = Date()) async -> Bool {
    await save(CareEvent(date: CareLog.eventDate(date, for: kind, in: journal), kind: kind))
  }

  func save(_ draft: CareEvent) async -> Bool {
    let event =
      session.map {
        CareEvent(id: draft.id, date: draft.date, kind: draft.kind, by: $0.caregiverID)
      }
      ?? draft
    guard phase == .ready, let summary, !failures.contains(where: { $0.id == event.id }) else {
      return false
    }
    switch event.kind {
    case .nursingStart where summary.openNursing != nil: return false
    case .nursingSwitch(let id, _) where summary.openNursing?.id != id: return false
    case .pumpStart where summary.openPump != nil: return false
    default: break
    }

    phase = .working
    show(nil)
    retryAnchors[event.id] = events.last?.id
    let result = await commit(
      event, expecting: expectedEntries[event.id], journal: journal, publisher: publisher)
    return await finish(result, for: event)
  }

  func validation(for id: UUID, replacement: Entry?) -> String? {
    CorrectionValidator.validate(
      entryID: id, replacement: replacement, events: events, now: Date()
    ).map(Self.message)
  }

  private static func message(for error: CorrectionError) -> String {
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

  func correct(
    _ id: UUID, replacement: Entry?, expecting value: Entry? = nil, eventID: UUID = UUID()
  ) async -> Bool {
    guard phase == .ready, !failures.contains(where: { $0.id == eventID }),
      value != nil || validation(for: id, replacement: replacement) == nil
    else {
      return false
    }
    if replacement == nil {
      guard let original = value ?? entries.first(where: { $0.id == id })?.value else {
        return false
      }
      pendingRemovals[eventID] = TimelineEntry(id: id, value: original)
    }
    expectedEntries[eventID] = value
    let observed = Timeline.observedIDs(for: id, in: events)
    return await save(
      CareEvent(
        id: eventID, kind: .correction(entryID: id, replacement: replacement, observed: observed)))
  }

  func undo() async -> Bool {
    guard let undoEntry else { return false }
    return await correct(undoEntry.id, replacement: undoEntry.value)
  }

  func retry(_ id: UUID) async -> Bool {
    guard phase != .working, let event = failures.first(where: { $0.id == id }) else {
      return false
    }
    phase = .working
    show(nil)
    do {
      let (snapshot, result) = try await Self.recover(
        event, after: retryAnchors[id], expecting: expectedEntries[id], journal: journal,
        publisher: publisher)
      project(snapshot)
      if let result { return await finish(result, for: event) }
      confirm(event)
      queueSync()
      return true
    } catch {
      unavailable()
      return false
    }
  }

  func discard(_ id: UUID) async {
    guard phase != .working, let event = failures.first(where: { $0.id == id }) else { return }
    phase = .working
    forget(id)
    guard await load(recovering: [event], publish: true) else {
      summary = nil
      return
    }
    if events.contains(event) {
      show(.alreadySaved, id: id)
      if syncEnabled {
        verifiedForSync.insert(id)
        queueSync()
      }
    } else if resultID == id || banner == .unreadable {
      show(nil)
    }
    phase = .ready
  }

  private func forget(_ id: UUID) {
    failures.removeAll { $0.id == id }
    retryAnchors.removeValue(forKey: id)
    expectedEntries.removeValue(forKey: id)
    pendingRemovals.removeValue(forKey: id)
  }

  private func show(_ banner: Banner?, id: UUID? = nil) {
    self.banner = banner
    resultID = id
  }

  func dismissSaved(_ eventID: UUID) {
    if case .saved(let event) = banner, event.id == eventID { show(nil) }
  }

}

extension QuickLogStore {
  private func finish(_ result: CommitResult, for event: CareEvent) async -> Bool {
    switch result {
    case .invalidEntry(let error):
      // Validation runs before any bytes are written. Retrying cannot recover this change.
      forget(event.id)
      if error == .entryChanged {
        guard await load() else { return false }
      }
      show(.rejected(Self.message(for: error)), id: event.id)
      phase = .ready
      failedCount += 1
      return false
    case .saved:
      // Reload entries written by shortcuts since the last refresh.
      if await load() {
        confirm(event)
        queueSync()
      } else {
        updateUndo(for: event)
        forget(event.id)
        savedCount += 1
      }
      return true
    case .alreadyRunning, .notRunning, .feedChanged, .alreadyStopped:
      let wasPending = failures.contains { $0.id == event.id }
      forget(event.id)
      if await load() {
        phase = .ready
        if let banner = closedSessionBanner(result) {
          show(banner, id: event.id)
          return false
        }
        switch event.kind {
        case .nursingStop(let id), .pumpStop(let id):
          show(.staleStop(staleStopMessage(for: id)), id: event.id)
        case .pumpAmount, .stopUndone:
          show(.rejected("This session changed. Check Timeline."), id: event.id)
        case .pump:
          show(.rejected("Check the amount, duration and end time."), id: event.id)
        default:
          if wasPending { show(.rejected("This session changed. Check Timeline."), id: event.id) }
        }
      }
      return false
    case .needsFirstUnlock, .notConfirmed:
      // Verification can fail after a write lands. Retry must check the same event.
      failures.removeAll { $0.id == event.id }
      failures.append(event)
      if await load(recovering: [event]) { phase = .ready }
      failedCount += 1
      return false
    }
  }

  private func load(recovering pending: [CareEvent] = [], publish: Bool = false) async -> Bool {
    do {
      project(
        try await Self.snapshot(
          journal: journal, pending: pending, publisher: publish ? publisher : nil))
      return true
    } catch {
      // Keep the last known summary (including the timer) behind disabled controls.
      unavailable()
      return false
    }
  }

  private func unavailable() {
    phase = .unavailable
    show(.unreadable)
  }

  private static func snapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?
  ) throws -> [CareEvent] {
    // One synchronized replay for the batch; publish only from this journal turn.
    let events = try journal.load(recovering: pending.first)
    for event in pending.dropFirst()
    where events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    if pending.isEmpty || pending.contains(where: events.contains) { publisher?.publish(events) }
    return events
  }

  func project(_ snapshot: [CareEvent]) {
    // Local saves and catch-up replay the same append-only practice journal.
    guard !syncEnabled || snapshot.count >= events.count else { return }
    events = snapshot
    timeline = Timeline(events: events)
    summary = Summary(timeline: timeline)
    if let removedEntry, entries.contains(where: { $0.id == removedEntry.id }) {
      self.removedEntry = nil
    }
  }

  private func confirm(_ event: CareEvent) {
    if syncEnabled { verifiedForSync.insert(event.id) }
    updateUndo(for: event)
    forget(event.id)
    switch event.kind {
    case .pumpStop(let startID) where pumpAmountTarget(for: startID) == event.id:
      confirmedPumpStop = event
    case .stopUndone(let id):
      if case .nursingStop = events.first(where: { $0.id == id })?.kind {
        resumedNursing = true
      } else {
        resumedNursing = false
      }
      if confirmedPumpStop?.id == id { confirmedPumpStop = nil }
    case .pumpAmount(let id, _) where confirmedPumpStop?.id == id:
      confirmedPumpStop = nil
    default: break
    }
    show(.saved(event), id: event.id)
    phase = .ready
    savedCount += 1
  }

  private func staleStopMessage(for startID: UUID) -> String {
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

  private func updateUndo(for event: CareEvent) {
    if case .correction(let id, let replacement, _) = event.kind {
      if replacement == nil, phase == .unavailable || !entries.contains(where: { $0.id == id }) {
        removedEntry = pendingRemovals[event.id]
      } else if removedEntry?.id == id {
        removedEntry = nil
      }
    }
  }

}
