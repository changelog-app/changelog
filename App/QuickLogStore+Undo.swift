import Core
import Foundation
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

    // Serialize the final journal write with log transitions, not just the UI check.
    func perform<Value>(_ operation: () throws -> Value) rethrows -> Value? {
      try generation.generation.withLock { current in
        guard current == expected else { return nil }
        return try operation()
      }
    }
  }
}

extension QuickLogStore {
  private enum StaleRemoval: Error { case logChanged }

  static func scopedSnapshot(
    journal: isolated Journal, pending: [CareEvent], publisher: SnapshotPublisher?,
    pairedStops: [UUID: CareEvent] = [:], removalWrite: RemovalGeneration.Write?
  ) throws -> JournalRead {
    func read() throws -> JournalRead {
      try snapshot(
        journal: journal, pending: pending, publisher: publisher, pairedStops: pairedStops)
    }
    guard let removalWrite else { return try read() }
    guard let history = try removalWrite.perform(read) else { throw StaleRemoval.logChanged }
    return history
  }

  static func commitScoped(
    _ event: CareEvent, expecting value: Entry?, journal: isolated Journal,
    publisher: SnapshotPublisher, removalWrite: RemovalGeneration.Write?
  ) async -> CommitResult {
    guard let removalWrite else {
      return await CareLog.commit(event, expecting: value, journal: journal, publisher: publisher)
    }
    do {
      return try removalWrite.perform {
        try CareLog.commitVerified(event, expecting: value, journal: journal, publisher: publisher)
      } ?? .notConfirmed
    } catch {
      return CareLog.needsFirstUnlock(
        error, protectedDataAvailable: await CareLog.protectedDataAvailable())
        ? .needsFirstUnlock : .notConfirmed
    }
  }

  struct UndoOffer {
    let id = UUID()
    let entry: TimelineEntry
    let deadline: Duration
    let scope: RemovalScope
    var pendingID: UUID?
    var failureReason: String?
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

  private var holdsRemovalUndo: Bool { undoTabVisible && undoAssistiveTechnology }

  func isCurrent(_ scope: RemovalScope?) -> Bool {
    guard let scope else { return true }
    return scope == removalScope && sharing?.account.isErasing != true
  }

  func removalWrite(_ scope: RemovalScope?) -> RemovalGeneration.Write? {
    scope.map { .init(generation: removalGeneration, expected: $0.generation) }
  }

  func checkRemovalResult(_ scope: RemovalScope?, id: UUID) -> Bool {
    guard isCurrent(scope) else {
      forget(id)
      if phase == .working { phase = .ready }
      return false
    }
    return true
  }

  func commitSave(_ event: CareEvent) async -> Bool {
    let scope = removalScopes[event.id]
    guard checkRemovalResult(scope, id: event.id) else { return false }
    let result = await commit(
      event, expecting: expectedEntries[event.id], journal: journal, publisher: publisher,
      removalWrite: removalWrite(scope))
    guard checkRemovalResult(scope, id: event.id) else { return false }
    return await finish(result, for: event, scope: scope)
  }

  func undo(offerID: UUID? = nil) async -> Bool {
    guard let offer = activeUndo, offerID == nil || offerID == offer.id, phase != .working
    else { return false }
    if let pendingID = offer.pendingID { return await retry(pendingID) }
    guard phase == .ready, validation(for: offer.entry.id, replacement: offer.entry.value) == nil
    else { return false }
    let id = UUID()
    undoOffer?.pendingID = id
    removalScopes[id] = offer.scope
    return await correct(offer.entry.id, replacement: offer.entry.value, eventID: id)
  }

  func updateUndoPresentation(visible: Bool, assistiveTechnology: Bool) {
    let leftHeldTab = holdsRemovalUndo && !visible
    let wasExpired = undoOffer != nil && activeUndo == nil
    undoTabVisible = visible
    undoAssistiveTechnology = assistiveTechnology
    if undoOffer?.pendingID == nil, leftHeldTab || wasExpired || activeUndo == nil { clearUndo() }
  }

  func leaveUndoTab() {
    if holdsRemovalUndo, undoOffer?.pendingID == nil { clearUndo() }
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
    guard let offer = undoOffer, offer.pendingID == nil,
      entries.contains(where: { $0.id == offer.entry.id })
    else { return }
    clearUndo()
  }

  func updateUndo(for event: CareEvent) {
    if case .correction(let id, let replacement, _) = event.kind {
      let entryIsGone = phase == .unavailable || !entries.contains { $0.id == id }
      let entry = pendingRemovals[event.id]
      let scope = removalScopes[event.id]
      if replacement == nil, entryIsGone, let entry, let scope, isCurrent(scope) {
        offerUndo(entry, scope: scope)
      } else if undoOffer?.entry.id == id {
        clearUndo()
      }
    } else if holdsRemovalUndo, undoOffer?.pendingID == nil {
      clearUndo()
    }
  }

  func cleanUpAccount(eraseThisIPhone: Bool) async throws {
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
    if eraseThisIPhone { resetAfterErase() }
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

  private func offerUndo(_ entry: TimelineEntry, scope: RemovalScope) {
    clearUndo()
    let offer = UndoOffer(
      entry: entry, deadline: undoClock.now() + Pebble.undoAutoDismiss, scope: scope)
    undoOffer = offer
    undoExpiry = Task { [weak self, undoClock] in
      do { try await undoClock.sleep(offer.deadline) } catch { return }
      guard let self, undoOffer?.id == offer.id, activeUndo == nil else { return }
      clearUndo()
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
      removalScopes[eventID] = removalScope
    }
    expectedEntries[eventID] = value
    let observed = Timeline.observedIDs(for: id, in: events)
    return await save(
      CareEvent(
        id: eventID, kind: .correction(entryID: id, replacement: replacement, observed: observed)))
  }
}
