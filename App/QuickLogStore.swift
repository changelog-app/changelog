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
  weak var sharing: CaregiverFlow? {
    didSet { if oldValue !== sharing { connectUndo(to: sharing) } }
  }
  weak var live: PracticeLiveSync?
  private(set) var events: [CareEvent] = []
  var newerNotice = NewerNoticeState()
  var syncState: SyncStateSnapshot?
  var catchUpFailed = false
  var verifiedForSync: Set<UUID> = []
  var recentSyncSaves: [UUID: Date] = [:]
  @ObservationIgnored var syncTask: Task<Void, Never>?
  private(set) var timeline = Timeline(events: [])
  private(set) var observedIDs: [UUID: [UUID]] = [:]
  var pendingRemovals: [UUID: PendingRemoval] = [:]
  @ObservationIgnored var removalSequence: UInt = 0
  @ObservationIgnored var lastOfferedRemoval: UInt = 0
  var expectedEntries: [UUID: Entry] = [:]
  private var retryAnchors: [UUID: UUID] = [:]
  private var pendingRadialMinutes: [UUID: Int] = [:]
  private var confirmedRadial: (id: UUID, minutes: Int)?
  private var confirmedReceipt: SavedReceipt?
  private(set) var pastFeedStops: [UUID: CareEvent] = [:]
  let undoClock: RemovalUndoClock
  let removalGeneration = RemovalGeneration()
  @ObservationIgnored var removalEpoch: UInt = 0
  var removalScopes: [UUID: RemovalScope] = [:]
  var undoObservations: [UUID: Set<UUID>] = [:]
  var undoOffer: UndoOffer?
  var undoTabVisible = false
  var undoAssistiveTechnology = false
  @ObservationIgnored var undoExpiry: Task<Void, Never>?
  /// The one event being written or checked now. `phase` alone can't tell whose save runs.
  var savingID: UUID?
  var entries: [TimelineEntry] { timeline.entries }
  @ObservationIgnored private var preferenceObserver: AnyCancellable?
  @ObservationIgnored var pendingWidgetRepublish = false
  var phase: Phase = .unloaded {
    didSet { flushWidgetPreferenceChange() }
  }
  private let clock: () -> Date
  private(set) var estimateNow: Date
  private(set) var summary: Summary? {
    didSet { updateEstimateClock() }
  }
  private(set) var banner: Banner?
  private(set) var resultID: UUID?
  private(set) var failures: [CareEvent] = []
  var birth = BirthDetailsState()
  private(set) var savedCount = 0
  private(set) var eraseGeneration = UUID()
  private(set) var failedCount = 0
  #if DEBUG
    @ObservationIgnored var testRemovalCommitBoundary: ((Bool) async -> Void)?
  #endif
  #if DEBUG && targetEnvironment(simulator)
    var qaFailNextStop = false
    var qaFailRemovalUndo = false
    @ObservationIgnored var qaBeforeNursingStop: (@MainActor (UUID) async throws -> Void)?
  #endif

  init(
    source: Source, widgetPublisher: SnapshotPublisher, accountFiles: AccountJournalFiles? = nil,
    clock: @escaping () -> Date = { .now }, undoClock: RemovalUndoClock = .continuous
  ) {
    self.clock = clock
    self.undoClock = undoClock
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
    preferenceObserver = observeWidgetPreferences()
  }

  func updateEstimateClock() { estimateNow = clock() }

  func updateJournal(_ write: JournalWrite) async throws -> Int {
    let canWrite = phase == .ready || phase == .unavailable
    guard canWrite, !syncEnabled, failures.isEmpty else { throw BackupStoreError.notReady }
    let previousPhase = phase
    phase = .working
    do {
      let (count, snapshot) = try await write(journal, publisher)
      if count > 0 || banner == .unreadable {
        clearUndo()
        show(nil)
      }
      newerNotice.entries = snapshot?.history.newerEntries
      if let snapshot {
        assign(snapshot)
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

  /// Set while the banner reports an entry logged just now.
  var receipt: SavedReceipt? {
    if case .saved = banner { confirmedReceipt } else { nil }
  }

  func radialMinutes(for id: UUID) -> Int? {
    if confirmedRadial?.id == id { return confirmedRadial?.minutes }
    return pendingRadialMinutes[id]
  }

  func save(_ draft: CareEvent, radialMinutes: Int? = nil) async -> Bool {
    let event =
      author.map { CareEvent(id: draft.id, date: draft.date, kind: draft.kind, by: $0) } ?? draft
    guard phase == .ready, let summary, !failures.contains(where: { $0.id == event.id }) else {
      return false
    }
    switch event.kind {
    case .nursingStart where radialMinutes == nil && summary.openNursing != nil: return false
    case .nursingSwitch(let id, _) where summary.openNursing?.id != id: return false
    default: break
    }

    phase = .working
    show(nil)
    retryAnchors[event.id] = events.last?.id
    pendingRadialMinutes[event.id] = radialMinutes
    return await commitSave(event)
  }

  func savePastFeed(side: Side?, duration: TimeInterval, endingAt end: Date) async -> Bool {
    guard phase == .ready, summary != nil, pastFeedStops.isEmpty else { return false }
    guard duration.isFinite, duration > 0 else {
      show(.rejected(Self.message(for: .endBeforeStart)))
      return false
    }
    let start = CareEvent(
      date: end.addingTimeInterval(-duration), kind: .nursingStart(side: side),
      by: author)
    let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id), by: start.by)
    pastFeedStops[start.id] = stop
    return await savePastFeed(start: start, stop: stop, recovering: false)
  }

  private func savePastFeed(start: CareEvent, stop: CareEvent, recovering: Bool) async -> Bool {
    AppReports.shared.saves([.kind: .nursing, .change: .added])
    phase = .working
    show(nil)
    Report.goes()
    do {
      let (result, snapshot) = try await Self.commitPastFeed(
        start: start, stop: stop, recovering: recovering, journal: journal, publisher: publisher)
      Report.isBack()
      if let snapshot {
        project(snapshot)
        // Use the start's "Feed saved" banner without offering to undo the stop.
        confirm(start)
        queueSync()
        return true
      }
      return await finish(result, for: start)
    } catch {
      Report.problem(.saveEntry, error, words: [.kind: .nursing])
      return await finish(.notConfirmed, for: start)
    }
  }

  func retry(_ id: UUID) async -> Bool {
    guard phase != .working, let event = failures.first(where: { $0.id == id }) else {
      return false
    }
    if let stop = pastFeedStops[id] {
      return await savePastFeed(start: event, stop: stop, recovering: true)
    }
    let scope = removalScopes[id]
    guard checkRemovalResult(scope, id: id) else { return false }
    phase = .working
    savingID = id
    defer { savingID = nil }
    show(nil)
    do {
      let (snapshot, result) = try await Self.recover(
        event, after: retryAnchors[id], expecting: expectedEntries[id], journal: journal,
        publisher: publisher, removalWrite: removalWrite(scope, undoID: id))
      if case .saved = result { renewRemoval(id) }
      if !isCurrent(scope) {
        if let result { return await finish(result, for: event, scope: scope) }
        return await reconcileLandedRemoval(event)
      }
      project(snapshot)
      if let result { return await finish(result, for: event, scope: scope) }
      confirm(event)
      queueSync()
      return true
    } catch {
      Report.problem(.saveEntry, error, words: event.words)
      guard checkRemovalResult(scope, id: id) else { return false }
      unavailable()
      explainUndoFailure(event)
      return false
    }
  }

  func forget(_ id: UUID) {
    if undoOffer?.pendingID == id { clearUndo() }
    removalScopes.removeValue(forKey: id)
    undoObservations.removeValue(forKey: id)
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

  /// A change that isn't written: refused with its reason, or kept until a retry writes it.
  func refuse(_ reason: String) {
    show(.rejected(reason), id: UUID())
    failedCount += 1
  }
  func keepForRetry(_ event: CareEvent) {
    retryAnchors[event.id] = events.last?.id
    failures.append(event)
    failedCount += 1
  }

  func clearSummary() { summary = nil }

  private func assign(_ snapshot: RestoredSnapshot) {
    Report.timed(.showEntries) {
      (events, timeline) = (snapshot.history.events, snapshot.timeline)
      (observedIDs, summary) = (snapshot.observedIDs, snapshot.summary)
    }
    AppReports.shared.handsOver()
  }

  func unavailable() {
    phase = .unavailable
    show(.unreadable)
  }
}

extension QuickLogStore {
  func resetAfterErase() {
    expectedEntries.removeAll()
    retryAnchors.removeAll()
    pendingRadialMinutes.removeAll()
    (confirmedRadial, confirmedReceipt) = (nil, nil)
    pastFeedStops.removeAll()
    failures.removeAll()
    syncState = nil
    verifiedForSync.removeAll()
    recentSyncSaves.removeAll()
    catchUpFailed = false
    eraseGeneration = UUID()
    show(nil)
    project(RestoredSnapshot(([], .none)))
  }

  func finish(
    _ result: CommitResult, for event: CareEvent, scope: RemovalScope? = nil,
    log: RestoredSnapshot? = nil
  ) async -> Bool {
    if case .saved = result { return await finishSaved(event, scope: scope, log: log) }
    guard checkRemovalResult(scope, id: event.id) else { return false }
    switch result {
    case .invalidEntry(let error):
      // Validation runs before any bytes are written. Retrying cannot recover this change.
      let wasRadial = pendingRadialMinutes[event.id] != nil
      forget(event.id)
      if error == .entryChanged || wasRadial {
        let loaded = await load(scope: scope)
        guard checkRemovalResult(scope, id: event.id), loaded else { return false }
      }
      show(.rejected(Self.message(for: error)), id: event.id)
      phase = .ready
      failedCount += 1
      return false
    case .saved: return true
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
        case .nursingStop(let id):
          show(.staleStop(staleStopMessage(for: id)), id: event.id)
        case .pumpAmount, .stopUndone:
          show(.rejected("This session changed. Check Today."), id: event.id)
        case .pump:
          show(.rejected("Check the amount, duration and start time."), id: event.id)
        default:
          if wasPending { show(.rejected("This session changed. Check Today."), id: event.id) }
        }
      }
      return false
    case .needsFirstUnlock, .notConfirmed:
      // Verification can fail after a write lands. Retry must check the same event.
      failures.removeAll { $0.id == event.id }
      failures.append(event)
      let loaded = await load(recovering: [event], scope: scope)
      guard checkRemovalResult(scope, id: event.id) else { return false }
      if loaded { phase = .ready }
      explainUndoFailure(event, result: result)
      failedCount += 1
      return false
    }
  }

  private func finishSaved(
    _ event: CareEvent, scope: RemovalScope?, log: RestoredSnapshot?
  ) async -> Bool {
    // `log` also has what shortcuts wrote since the last refresh. The entry and its message show in one update.
    if let log, isCurrent(scope) { project(log) }
    let loaded = if log == nil { await load(scope: scope) } else { true }
    guard isCurrent(scope) else { return await reconcileLandedRemoval(event) }
    if loaded {
      confirm(event)
      queueSync()
    } else {
      updateUndo(for: event)
      confirmedRadial = pendingRadialMinutes[event.id].map { (event.id, $0) }
      forget(event.id)
      savedCount += 1
    }
    return true
  }

  func project(_ snapshot: RestoredSnapshot) {
    // Archive can shrink the real journal before the first live pass.
    guard session == nil || snapshot.history.events.count >= events.count else { return }
    newerNotice.entries = snapshot.history.newerEntries
    assign(snapshot)
    reconcileUndo()
  }

  func confirm(_ event: CareEvent, offerUndo: Bool = true) {
    if syncEnabled { recordSyncSave(event.id, paired: pastFeedStops[event.id]?.id) }
    if offerUndo { updateUndo(for: event) }
    confirmedRadial = pendingRadialMinutes[event.id].map { (event.id, $0) }
    confirmedReceipt = SavedReceipt(
      event, end: pastFeedStops[event.id]?.date, radialMinutes: pendingRadialMinutes[event.id],
      now: clock())
    forget(event.id)
    show(.saved(event), id: event.id)
    phase = .ready
    savedCount += 1
  }
}
