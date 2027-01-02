import Core
import Foundation
import Supabase
import Synchronization

struct RemovalUndoClock: Sendable {
  let now: @MainActor @Sendable () -> Duration
  let sleep: @MainActor @Sendable (Duration) async throws -> Void

  static let continuous: Self = {
    let clock = ContinuousClock()
    let start = clock.now
    return Self(
      now: { start.duration(to: clock.now) },
      sleep: { try await clock.sleep(until: start.advanced(by: $0)) })
  }()
}

final class RemovalGeneration: Sendable {
  private let generation = Mutex<UInt>(0)

  func advance() -> UInt {
    generation.withLock {
      $0 += 1
      return $0
    }
  }

  struct Write: Sendable {
    let generation: RemovalGeneration
    let expected: UInt
    let accountIsCurrent: @Sendable () -> Bool
    let undoObservations: Set<UUID>?

    // Serialize the final journal write with log transitions, not just the UI check.
    func perform<Value>(_ operation: () throws -> Value) rethrows -> Value? {
      try generation.generation.withLock { current in
        guard current == expected, accountIsCurrent() else { return nil }
        return try operation()
      }
    }
  }
}

extension QuickLogStore {
  enum StaleRemoval: Error { case logChanged }

  static func scopedSnapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?,
    pairedStops: [UUID: CareEvent] = [:], removalWrite: RemovalGeneration.Write?
  ) throws -> RestoredSnapshot {
    func read() throws -> RestoredSnapshot {
      try snapshot(
        journal: journal, pending: pending, publisher: publisher, pairedStops: pairedStops)
    }
    guard let removalWrite else { return try read() }
    guard let snapshot = try removalWrite.perform(read) else { throw StaleRemoval.logChanged }
    return snapshot
  }

  static func commitScoped(
    _ event: CareEvent, expecting value: Entry?, journal: isolated Journal,
    publisher: SnapshotPublisher, removalWrite: RemovalGeneration.Write?
  ) async -> CareLog.Commit {
    guard let removalWrite else {
      return await CareLog.commit(event, expecting: value, journal: journal, publisher: publisher)
    }
    do {
      return try removalWrite.perform {
        guard
          try canApplyUndo(
            event, expecting: value, observations: removalWrite.undoObservations, journal: journal)
        else {
          return (.invalidEntry(.entryChanged), nil)
        }
        return try CareLog.commitVerified(
          event, expecting: value, journal: journal, publisher: publisher)
      } ?? (.invalidEntry(.entryChanged), nil)
    } catch {
      let locked = CareLog.needsFirstUnlock(
        error, protectedDataAvailable: await CareLog.protectedDataAvailable())
      if !locked { Report.problem(.saveEntry, error, words: event.words) }
      return (locked ? .needsFirstUnlock : .notConfirmed, nil)
    }
  }

  private static func canApplyUndo(
    _ event: CareEvent, expecting value: Entry?, observations: Set<UUID>?,
    journal: isolated Journal
  ) throws -> Bool {
    guard let observations, case .correction(let target, .some, _) = event.kind else { return true }
    let events = try journal.load()
    let observed = Set(Timeline.observedIDs(for: target, in: events))
    let current = journal.timeline(of: events).entries.first { $0.id == target }?.value
    return observed == observations && current == value
  }

  struct UndoOffer {
    let id: UUID
    let entry: TimelineEntry
    /// The entry as the change left it. Nil after a removal.
    let edited: Entry?
    let deadline: Duration
    let scope: RemovalScope
    let observations: Set<UUID>
    let canHold: Bool
    var pendingID: UUID?
    var failureReason: String?

    var replacement: Entry { edited == nil ? entry.value : entry.value.canonicalizingGrowth }
  }

  /// A change that offers Undo once it is saved.
  struct PendingRemoval {
    let entry: TimelineEntry
    /// Nil for a removal.
    var edited: Entry?
    /// Everything known about the entry before the change.
    let seen: Set<UUID>
    var sequence: UInt
  }

  enum UndoStatus: Equatable {
    case offered(blocked: String?)
    case running
    case failed(CareEvent, reason: String)

    var failure: CareEvent? {
      if case .failed(let event, _) = self { return event }
      return nil
    }
  }

  struct RemovalScope: Equatable {
    let generation: UInt
    let user: UUID?
    let member: CaregiverFlow.LiveMembership?
  }

  var removalScope: RemovalScope {
    RemovalScope(
      generation: removalEpoch, user: sharing?.currentUser,
      member: sharing?.liveMembership)
  }

  var activeUndo: UndoOffer? {
    guard let undoOffer, isCurrent(undoOffer.scope) else { return nil }
    guard undoOffer.pendingID != nil || holdsRemovalUndo || undoClock.now() < undoOffer.deadline
    else { return nil }
    return undoOffer
  }

  var undoEntry: TimelineEntry? { activeUndo?.entry }

  var undoStatus: UndoStatus? {
    guard let offer = activeUndo else { return nil }
    if let pendingID = offer.pendingID {
      if savingID == pendingID { return .running }
      if let event = failures.first(where: { $0.id == pendingID }) {
        return .failed(event, reason: offer.failureReason ?? "Your entry is kept on this screen.")
      }
    }
    return .offered(blocked: validation(for: offer.entry.id, replacement: offer.replacement))
  }

  var canUndo: Bool {
    switch undoStatus {
    case .offered(let blocked): phase == .ready && blocked == nil
    case .failed: phase != .working
    case .running, nil: false
    }
  }

  private var holdsRemovalUndo: Bool {
    undoOffer?.canHold == true && undoTabVisible && undoAssistiveTechnology
  }

  func isCurrent(_ scope: RemovalScope?) -> Bool {
    guard let scope else { return true }
    return scope == removalScope && sharing?.account.isErasing != true
  }

  func removalWrite(_ scope: RemovalScope?, undoID: UUID? = nil) -> RemovalGeneration.Write? {
    guard let scope else { return nil }
    let usesRealJournal = journal === CareJournal.shared
    let auth = usesRealJournal ? SyncClient.shared?.auth : nil
    let user = auth?.currentUser?.id
    // An unfinished erase still allows local changes. One that begins before the write stops it.
    let erasing = PhoneErase.blocked
    return .init(
      generation: removalGeneration, expected: scope.generation,
      accountIsCurrent: { PhoneErase.blocked == erasing && auth?.currentUser?.id == user },
      undoObservations: undoID.flatMap { undoObservations[$0] })
  }

  func checkRemovalResult(_ scope: RemovalScope?, id: UUID) -> Bool {
    guard isCurrent(scope) else {
      forget(id)
      if phase == .working { phase = .ready }
      return false
    }
    return true
  }

  /// A retry that writes only now is the newest removal. One found already written keeps its place.
  func renewRemoval(_ id: UUID) {
    guard pendingRemovals[id] != nil else { return }
    removalSequence += 1
    pendingRemovals[id]?.sequence = removalSequence
  }

  func commitSave(_ event: CareEvent) async -> Bool {
    AppReports.shared.saves(event.words)
    savingID = event.id
    defer { savingID = nil }
    let scope = removalScopes[event.id]
    guard checkRemovalResult(scope, id: event.id) else { return false }
    let write = removalWrite(scope, undoID: event.id)
    let expected = expectedEntries[event.id]
    #if DEBUG && targetEnvironment(simulator)
      if qaFailRemovalUndo, write?.undoObservations != nil {
        return await finish(.needsFirstUnlock, for: event, scope: scope)
      }
    #endif
    #if DEBUG
      if scope != nil { await testRemovalCommitBoundary?(false) }
    #endif
    Report.goes()
    let (result, log) = await commit(
      event, expecting: expected, journal: journal, publisher: publisher,
      removalWrite: write)
    Report.isBack()
    #if DEBUG
      if scope != nil { await testRemovalCommitBoundary?(true) }
    #endif
    return await finish(result, for: event, scope: scope, log: log)
  }

  func reconcileLandedRemoval(_ event: CareEvent) async -> Bool {
    forget(event.id)
    let current = removalScope
    let loaded = await load(scope: current)
    if loaded, isCurrent(current), events.contains(event) {
      // Reconcile the journal that is open now, without recreating the old Undo.
      confirm(event, offerUndo: false)
      queueSync()
    } else if phase == .working {
      phase = .ready
    }
    return true
  }

  func undo(offerID: UUID? = nil) async -> Bool {
    guard let offer = activeUndo, offerID == nil || offerID == offer.id, phase != .working
    else { return false }
    if let pendingID = offer.pendingID { return await retry(pendingID) }
    guard phase == .ready, validation(for: offer.entry.id, replacement: offer.replacement) == nil
    else { return false }
    let id = UUID()
    undoOffer?.pendingID = id
    removalScopes[id] = offer.scope
    undoObservations[id] = offer.observations
    return await correct(
      offer.entry.id, replacement: offer.replacement, expecting: offer.edited, eventID: id,
      takingBack: offer.edited == nil ? nil : offer.id)
  }

  func updateUndoPresentation(visible: Bool, assistiveTechnology: Bool) {
    let leftHeldTab = holdsRemovalUndo && !visible
    let wasExpired = undoOffer != nil && activeUndo == nil
    undoTabVisible = visible
    undoAssistiveTechnology = assistiveTechnology
    if undoOffer?.pendingID == nil, leftHeldTab || wasExpired || activeUndo == nil { clearUndo() }
  }

  func clearUndo() {
    undoExpiry?.cancel()
    undoExpiry = nil
    undoOffer = nil
  }

  func connectUndo(to flow: CaregiverFlow?) {
    invalidateRemovalUndo()
    flow?.invalidateUndo = { [weak self, weak flow] in
      if let self, sharing === flow { invalidateRemovalUndo() }
    }
  }

  func invalidateRemovalUndo() {
    removalEpoch = removalGeneration.advance()
    clearUndo()
    for id in Array(removalScopes.keys) { forget(id) }
  }

  func reconcileUndo() {
    guard let offer = undoOffer, offer.pendingID == nil else { return }
    let current = entries.first { $0.id == offer.entry.id }?.value
    let unseen =
      offer.edited != nil
      && Set(observedIDs[offer.entry.id] ?? []) != offer.observations
    if current != offer.edited || unseen { clearUndo() }
  }

  func updateUndo(for event: CareEvent) {
    if let (change, scope) = landedChange(event) {
      guard change.sequence > lastOfferedRemoval else { return }
      lastOfferedRemoval = change.sequence
      offerUndo(change, eventID: event.id, scope: scope)
    } else if case .correction(let id, _, _) = event.kind {
      if undoOffer?.entry.id == id || offersEditUndo { clearUndo() }
    } else if offersEditUndo || (holdsRemovalUndo && undoOffer?.pendingID == nil) {
      clearUndo()
    }
  }

  /// The change this event made, if the entry is still as it left it.
  private func landedChange(_ event: CareEvent) -> (PendingRemoval, RemovalScope)? {
    guard var change = pendingRemovals[event.id], let scope = removalScopes[event.id],
      isCurrent(scope)
    else { return nil }
    // As saved: an old build's time loses its fraction of a millisecond.
    if case .correction(_, let replacement, _) = event.kind { change.edited = replacement }
    let value = entries.first { $0.id == change.entry.id }?.value
    return phase == .unavailable || value == change.edited ? (change, scope) : nil
  }

  /// Any later save replaces it: that save's own Undo would have the same name.
  private var offersEditUndo: Bool {
    undoOffer?.edited != nil && undoOffer?.pendingID == nil
  }

  func cleanUpAccount(
    eraseThisIPhone: Bool, defaults: UserDefaults = .standard
  ) async throws {
    guard let accountFiles, phase != .working else { throw BackupStoreError.notReady }
    invalidateRemovalUndo()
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
      resetAfterErase()
      birth = BirthDetailsState(wasRead: true)
      PercentileHint.reset(in: defaults)
    }
    phase = eraseThisIPhone ? .ready : previousPhase
  }

  func explainUndoFailure(_ event: CareEvent, result: CommitResult = .notConfirmed) {
    guard undoOffer?.pendingID == event.id else { return }
    if phase == .unavailable {
      undoOffer?.failureReason = "Can't read your journal"
    } else if case .needsFirstUnlock = result {
      undoOffer?.failureReason = ShortcutEnvironment.unlockReply
    } else {
      undoOffer?.failureReason = nil
    }
  }

  private func offerUndo(_ change: PendingRemoval, eventID: UUID, scope: RemovalScope) {
    clearUndo()
    let offer = UndoOffer(
      id: eventID, entry: change.entry, edited: change.edited,
      deadline: undoClock.now() + Pebble.undoAutoDismiss, scope: scope,
      observations: change.seen.union([eventID]), canHold: undoTabVisible)
    undoOffer = offer
    undoExpiry = Task { [weak self, undoClock] in
      do { try await undoClock.sleep(offer.deadline) } catch { return }
      guard let self, undoOffer?.id == offer.id, activeUndo == nil else { return }
      clearUndo()
    }
  }
}
