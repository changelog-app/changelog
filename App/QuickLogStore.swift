import Combine
import Core
import Foundation
import Observation

@MainActor
@Observable
final class QuickLogStore {
  let journal: Journal
  var sharingSourceJournal: Journal { journal }
  let publisher: SnapshotPublisher
  let accountFiles: AccountJournalFiles?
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
  private var pendingRadialMinutes: [UUID: Int] = [:]
  private var confirmedRadial: (id: UUID, minutes: Int)?
  private(set) var pastFeedStops: [UUID: CareEvent] = [:]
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
  @ObservationIgnored private var preferenceObserver: AnyCancellable?
  var phase: Phase = .unloaded
  private let clock: () -> Date
  private(set) var estimateNow: Date
  private(set) var summary: Summary? {
    didSet { updateEstimateClock() }
  }
  private(set) var banner: Banner?
  private(set) var resultID: UUID?
  private(set) var failures: [CareEvent] = []
  var hasPendingPastFeed: Bool { failures.contains { pastFeedStops[$0.id] != nil } }
  private(set) var savedCount = 0
  private(set) var eraseGeneration = UUID()
  private(set) var failedCount = 0
  #if DEBUG && targetEnvironment(simulator)
    var qaFailNextStop = false
    @ObservationIgnored var qaBeforeNursingStop: (@MainActor (UUID) async throws -> Void)?
  #endif

  init(
    source: Source, widgetPublisher: SnapshotPublisher, accountFiles: AccountJournalFiles? = nil,
    clock: @escaping () -> Date = { .now }
  ) {
    self.clock = clock
    estimateNow = clock()
    switch source {
    case .local(let journal):
      self.journal = journal
      publisher = widgetPublisher
      self.accountFiles = accountFiles ?? (journal === CareJournal.shared ? .live : nil)
      session = nil
    case .practice(let session):
      journal = session.journal
      publisher = .disabled
      self.session = session
      self.accountFiles = nil
    }
    preferenceObserver = observeEstimatePreferences(on: publisher)
  }

  func updateEstimateClock() { estimateNow = clock() }

  func updateJournal(_ write: JournalWrite) async throws -> Int {
    let canWrite = phase == .ready || phase == .unavailable
    guard canWrite, failures.isEmpty else { throw BackupStoreError.notReady }
    let previousPhase = phase
    phase = .working
    do {
      let (count, snapshot) = try await write(journal, publisher)
      if count > 0 || banner == .unreadable {
        removedEntry = nil
        confirmedPumpStop = nil
        show(nil)
      }
      if let snapshot {
        events = snapshot.events
        timeline = snapshot.timeline
        summary = snapshot.summary
        phase = .ready
      } else {
        unavailable()
      }
      return count
    } catch {
      phase = previousPhase
      throw error
    }
  }

  func radialMinutes(for id: UUID) -> Int? {
    if confirmedRadial?.id == id { return confirmedRadial?.minutes }
    return pendingRadialMinutes[id]
  }

  func save(_ draft: CareEvent, radialMinutes: Int? = nil) async -> Bool {
    let event =
      session.map {
        CareEvent(id: draft.id, date: draft.date, kind: draft.kind, by: $0.caregiverID)
      }
      ?? draft
    guard phase == .ready, let summary, !failures.contains(where: { $0.id == event.id }) else {
      return false
    }
    switch event.kind {
    case .nursingStart where radialMinutes == nil && summary.openNursing != nil: return false
    case .nursingSwitch(let id, _) where summary.openNursing?.id != id: return false
    case .pumpStart where radialMinutes == nil && summary.openPump != nil: return false
    default: break
    }

    phase = .working
    show(nil)
    retryAnchors[event.id] = events.last?.id
    pendingRadialMinutes[event.id] = radialMinutes
    let result = await commit(
      event, expecting: expectedEntries[event.id], journal: journal, publisher: publisher)
    return await finish(result, for: event)
  }

  func savePastFeed(side: Side?, duration: TimeInterval, endingAt end: Date) async -> Bool {
    guard phase == .ready, summary != nil, pastFeedStops.isEmpty else { return false }
    guard duration.isFinite, duration > 0 else {
      show(.rejected(Self.message(for: .endBeforeStart)))
      return false
    }
    let start = CareEvent(
      date: end.addingTimeInterval(-duration), kind: .nursingStart(side: side),
      by: session?.caregiverID)
    let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id), by: start.by)
    pastFeedStops[start.id] = stop
    return await savePastFeed(start: start, stop: stop, recovering: false)
  }

  private func savePastFeed(start: CareEvent, stop: CareEvent, recovering: Bool) async -> Bool {
    phase = .working
    show(nil)
    do {
      let (result, snapshot) = try await Self.commitPastFeed(
        start: start, stop: stop, recovering: recovering, journal: journal, publisher: publisher)
      if let snapshot {
        project(snapshot.events)
        // Use the start's "Feed saved" banner without offering to undo the stop.
        confirm(start)
        queueSync()
        return true
      }
      return await finish(result, for: start)
    } catch {
      return await finish(.notConfirmed, for: start)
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

  func retry(_ id: UUID) async -> Bool {
    guard phase != .working, let event = failures.first(where: { $0.id == id }) else {
      return false
    }
    if let stop = pastFeedStops[id] {
      return await savePastFeed(start: event, stop: stop, recovering: true)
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
    let pairedStop = pastFeedStops[id]
    if pairedStop == nil { forget(id) }
    guard await load(recovering: [event], publish: true) else {
      summary = nil
      return
    }
    if pairedStop != nil { forget(id) }
    if events.contains(event) {
      show(.alreadySaved, id: id)
      if syncEnabled {
        verifiedForSync.insert(id)
        if let pairedStop { verifiedForSync.insert(pairedStop.id) }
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
    pastFeedStops.removeValue(forKey: id)
    expectedEntries.removeValue(forKey: id)
    pendingRemovals.removeValue(forKey: id)
    pendingRadialMinutes.removeValue(forKey: id)
  }

  func show(_ banner: Banner?, id: UUID? = nil) {
    self.banner = banner
    resultID = id
  }

  func dismissSaved(_ eventID: UUID) {
    if case .saved(let event) = banner, event.id == eventID { show(nil) }
  }
}

extension QuickLogStore {
  func cleanUpAccount(eraseThisIPhone: Bool) async throws {
    guard let accountFiles, phase != .working else { throw BackupStoreError.notReady }
    let previousPhase = phase
    phase = .working
    do {
      try await accountFiles.cleanUp(
        erase: eraseThisIPhone, journal: journal, widgetPublisher: publisher)
    } catch {
      phase = previousPhase
      throw error
    }
    if eraseThisIPhone {
      pendingRemovals.removeAll()
      expectedEntries.removeAll()
      retryAnchors.removeAll()
      pendingRadialMinutes.removeAll()
      confirmedRadial = nil
      pastFeedStops.removeAll()
      failures.removeAll()
      syncState = nil
      verifiedForSync.removeAll()
      catchUpFailed = false
      removedEntry = nil
      confirmedPumpStop = nil
      resumedNursing = false
      timelinePastPumpPresented = false
      eraseGeneration = UUID()
      show(nil)
      project([])
    }
    phase = eraseThisIPhone ? .ready : previousPhase
  }

  private func finish(_ result: CommitResult, for event: CareEvent) async -> Bool {
    switch result {
    case .invalidEntry(let error):
      // Validation runs before any bytes are written. Retrying cannot recover this change.
      let wasRadial = pendingRadialMinutes[event.id] != nil
      forget(event.id)
      if error == .entryChanged || wasRadial {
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
        confirmedRadial = pendingRadialMinutes[event.id].map { (event.id, $0) }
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

  func confirm(_ event: CareEvent) {
    if syncEnabled {
      verifiedForSync.insert(event.id)
      if let stop = pastFeedStops[event.id] { verifiedForSync.insert(stop.id) }
    }
    updateUndo(for: event)
    confirmedRadial = pendingRadialMinutes[event.id].map { (event.id, $0) }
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
