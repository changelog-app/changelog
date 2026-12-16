import Core
import Foundation
import Observation

@MainActor
@Observable
final class QuickLogStore {
  enum Phase {
    case unloaded, working, ready, retryable, unavailable
  }

  enum Banner: Equatable {
    case saved(CareEvent)
    case failed(CareEvent)
    case rejected(String)
    case staleStop(String)
    case unreadable
  }

  private let journal: Journal
  private let publisher: SnapshotPublisher
  private var events: [CareEvent] = []
  private var timeline = Timeline(events: [])
  private var pendingRemoval: TimelineEntry?
  private var expectedEntry: Entry?
  var confirmedPumpStop: CareEvent?
  var timelinePastPumpPresented = false
  private(set) var resumedNursing = false
  private(set) var undoEntry: TimelineEntry?
  var entries: [TimelineEntry] { timeline.entries }
  private(set) var phase: Phase = .unloaded
  private(set) var summary: Summary?
  private(set) var banner: Banner?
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
    let pending: CareEvent?
    if case .failed(let event) = banner {
      pending = event
    } else {
      pending = nil
    }
    phase = .working
    guard await load(recovering: pending, publish: summary == nil || pending != nil) else {
      return
    }
    if let pending {
      if events.contains(pending) {
        confirm(pending)
      } else {
        phase = .retryable
      }
    } else {
      if banner == .unreadable { banner = nil }
      phase = .ready
    }
  }

  func save(_ kind: CareEvent.Kind, at date: Date = Date()) async -> Bool {
    guard phase == .ready, let summary else { return false }
    switch kind {
    case .nursingStart where summary.openNursing != nil: return false
    case .nursingSwitch(let id, _) where summary.openNursing?.id != id: return false
    case .pumpStart where summary.openPump != nil: return false
    default: break
    }

    phase = .working
    banner = nil
    return await append(CareEvent(date: date, kind: kind))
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

  func correct(_ id: UUID, replacement: Entry?, expecting value: Entry? = nil) async -> Bool {
    guard phase == .ready, value != nil || validation(for: id, replacement: replacement) == nil
    else {
      return false
    }
    if replacement == nil {
      guard let original = value ?? entries.first(where: { $0.id == id })?.value else {
        return false
      }
      pendingRemoval = TimelineEntry(id: id, value: original)
    }
    expectedEntry = value
    return await save(.correction(entryID: id, replacement: replacement))
  }

  func undo() async -> Bool {
    guard let undoEntry else { return false }
    return await correct(undoEntry.id, replacement: undoEntry.value)
  }

  func retry() async -> Bool {
    guard phase == .retryable, case .failed(let event) = banner else { return false }
    phase = .working
    guard await load(recovering: event, publish: true) else { return false }
    if events.contains(event) {
      confirm(event)
      return true
    }
    return await append(event)
  }

  func dismissSaved(_ eventID: UUID) {
    if case .saved(let event) = banner, event.id == eventID { banner = nil }
  }

  private func append(_ event: CareEvent) async -> Bool {
    let result = await commit(event)
    switch result {
    case .invalidEntry(let error):
      // Validation runs before any bytes are written. Retrying cannot recover this change.
      pendingRemoval = nil
      expectedEntry = nil
      failedCount += 1
      if error == .entryChanged {
        guard await load(recovering: nil) else { return false }
      }
      banner = .rejected(Self.message(for: error))
      phase = .ready
      return false
    case .saved:
      expectedEntry = nil
      // Reload entries written by shortcuts since the last refresh.
      if await load(recovering: nil) {
        confirm(event)
      } else {
        updateUndo(for: event)
        savedCount += 1
      }
      return true
    case .alreadyRunning, .notRunning, .feedChanged:
      if await load(recovering: nil) {
        phase = .ready
        switch event.kind {
        case .nursingStop(let id), .pumpStop(let id):
          banner = .staleStop(staleStopMessage(for: id))
        case .pumpAmount, .stopUndone:
          banner = .rejected("This session changed. Check Timeline.")
        case .pump:
          banner = .rejected("Check the amount, duration and end time.")
        default: banner = nil
        }
      }
      return false
    case .needsFirstUnlock, .notConfirmed:
      // Verification can fail after a write lands. Retry must check the same event.
      banner = .failed(event)
      phase = .retryable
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
      event, expecting: expectedEntry, journal: journal, publisher: publisher)
  }

  private func load(recovering event: CareEvent?, publish: Bool = false) async -> Bool {
    do {
      events = try await CareLog.load(
        journal: journal, recovering: event, publisher: publish ? publisher : nil)
      project()
      return true
    } catch {
      // Keep the last known summary (including the timer) behind disabled controls.
      phase = .unavailable
      if let event {
        banner = .failed(event)
        failedCount += 1
      } else {
        banner = .unreadable
      }
      return false
    }
  }

  private func project() {
    timeline = Timeline(events: events)
    summary = Summary(timeline: timeline)
  }

  private func confirm(_ event: CareEvent) {
    expectedEntry = nil
    updateUndo(for: event)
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
    banner = .saved(event)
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
      if replacement == nil {
        undoEntry = pendingRemoval
        pendingRemoval = nil
      } else if undoEntry?.id == id {
        undoEntry = nil
      }
    }
  }
}
