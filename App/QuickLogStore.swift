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
    case alreadySaved
    case unreadable
  }

  private let journal: Journal
  private let publisher: SnapshotPublisher
  private var events: [CareEvent] = []
  private var timeline = Timeline(events: [])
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
        if case .correction(let id, .some) = $0.kind { return id == removedEntry.id }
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
  #endif

  var lastMilkType: MilkType? { summary?.lastMilkType }

  func pumpAmountTarget(for entryID: UUID) -> UUID? {
    timeline.pumpAmountTarget(for: entryID)
  }

  init(journal: Journal, publisher: SnapshotPublisher = .live) {
    self.journal = journal
    self.publisher = publisher
  }

  func refresh() async {
    guard phase != .working else { return }
    let pending = failures
    phase = .working
    guard await load(recovering: pending, publish: summary == nil || !pending.isEmpty) else {
      return
    }
    if banner == .unreadable { show(nil) }
    for event in pending where events.contains(event) {
      confirm(event)
    }
    phase = .ready
  }

  func save(_ kind: CareEvent.Kind, at date: Date = Date()) async -> Bool {
    await save(CareEvent(date: date, kind: kind))
  }

  func save(_ event: CareEvent) async -> Bool {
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
    return await append(event)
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
    return await save(
      CareEvent(id: eventID, kind: .correction(entryID: id, replacement: replacement)))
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
      events = snapshot
      project()
      if let result { return await finish(result, for: event) }
      confirm(event)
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

  private func append(_ event: CareEvent) async -> Bool {
    let result = await commit(event)
    return await finish(result, for: event)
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
      } else {
        updateUndo(for: event)
        forget(event.id)
        savedCount += 1
      }
      return true
    case .alreadyRunning, .notRunning, .feedChanged:
      let wasPending = failures.contains { $0.id == event.id }
      forget(event.id)
      if await load() {
        phase = .ready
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

  private func commit(_ event: CareEvent) async -> CommitResult {
    #if DEBUG && targetEnvironment(simulator)
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return .notConfirmed
      }
    #endif
    return await CareLog.commit(
      event, expecting: expectedEntries[event.id], journal: journal, publisher: publisher)
  }

  private func load(recovering pending: [CareEvent] = [], publish: Bool = false) async -> Bool {
    do {
      events = try await Self.snapshot(
        journal: journal, pending: pending, publisher: publish ? publisher : nil)
      project()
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

  private static func recover(
    _ event: CareEvent, after anchor: UUID?, expecting value: Entry?, journal: isolated Journal,
    publisher: SnapshotPublisher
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
      return (events, .feedChanged)
    }
    let start: Entry? =
      switch event.kind {
      case .nursingStart(let side): .nursing(start: event.date, end: nil, side: side)
      case .pumpStart: .pumping(start: event.date)
      default: nil
      }
    if let start {
      let error = CorrectionValidator.validateTimes(
        start, excluding: event.id, timeline: Timeline(events: events), now: .now)
      if let error { return (events, .invalidEntry(error)) }
    }
    // Keep stale checks and append on the journal actor, including Shortcut writes.
    return (
      events, await CareLog.commit(event, expecting: value, journal: journal, publisher: publisher)
    )
  }

  private nonisolated static func overtakes(
    _ newer: CareEvent.Kind, pending: CareEvent.Kind, amountOwner: UUID?
  ) -> Bool {
    switch (pending, newer) {
    case (.pumpAmount, .correction(let id, _)): id == amountOwner
    case (.nursingStart, .nursingStart), (.pumpStart, .pumpStart): true
    case (.nursingSwitch(let id, _), .nursingSwitch(let other, _)),
      (.nursingSwitch(let id, _), .nursingStop(let other)),
      (.nursingStop(let id), .nursingSwitch(let other, _)),
      (.nursingStop(let id), .nursingStop(let other)),
      (.pumpStop(let id), .pumpStop(let other)),
      (.pumpAmount(let id, _), .pumpAmount(let other, _)),
      (.correction(let id, _), .correction(let other, _)),
      (.nursingSwitch(let id, _), .correction(let other, _)),
      (.nursingStop(let id), .correction(let other, _)),
      (.pumpStop(let id), .correction(let other, _)):
      id == other
    default: false
    }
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

  private func project() {
    timeline = Timeline(events: events)
    summary = Summary(timeline: timeline)
    if let removedEntry, entries.contains(where: { $0.id == removedEntry.id }) {
      self.removedEntry = nil
    }
  }

  private func confirm(_ event: CareEvent) {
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
    if case .correction(let id, let replacement) = event.kind {
      if replacement == nil, phase == .unavailable || !entries.contains(where: { $0.id == id }) {
        removedEntry = pendingRemovals[event.id]
      } else if removedEntry?.id == id {
        removedEntry = nil
      }
    }
  }
}
