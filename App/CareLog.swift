import Core
import Foundation
import Synchronization

#if canImport(UIKit)
  import UIKit
#endif

#if DEBUG && targetEnvironment(simulator)
  final class SyntheticSaveScenario: Sendable {
    enum Fault { case beforeAppend, afterAppend }

    static let current = SyntheticSaveScenario(arguments: ProcessInfo.processInfo.arguments)
    let journal: Journal
    let keepSavedBanner: Bool
    private let backdateNursingStart: Bool
    private let faults: Mutex<[Fault]>

    private init?(arguments: [String]) {
      guard arguments.contains("-syntheticJournal") else { return nil }
      keepSavedBanner = arguments.contains("-syntheticKeepSavedBanner")
      journal = Journal(
        url: FileManager.default.temporaryDirectory.appending(path: "\(UUID())/events.jsonl"))
      backdateNursingStart = arguments.contains("-syntheticThreeMinuteFeed")
      let options = zip(arguments, arguments.dropFirst())
      faults = Mutex(
        options.compactMap { flag, kind in
          guard kind == "diaper" else { return nil }
          switch flag {
          case "-syntheticSaveFailure": return .beforeAppend
          case "-syntheticUnconfirmedWrite": return .afterAppend
          default: return nil
          }
        })
    }

    func takeFault(for event: CareEvent, in target: Journal) -> Fault? {
      guard target === journal, case .diaper = event.kind else { return nil }
      return faults.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    }

    func eventDate(_ date: Date, for kind: CareEvent.Kind, in target: Journal) -> Date {
      guard target === journal, backdateNursingStart, case .nursingStart = kind else { return date }
      return date.addingTimeInterval(-180)
    }
  }
#endif

enum CareJournal {
  static let shared = Journal(
    url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "CareJournal/events.jsonl"))

  static func prepareForEdits(_ journal: isolated Journal) throws {
    if journal === shared { try journal.upgradeGrowthStorage() }
  }
}

enum CommitResult: Equatable, Sendable {
  case saved
  case alreadyRunning(CareEvent)
  case notRunning
  case feedChanged
  /// The session ended first elsewhere (sync-design §3.4); nothing was written.
  case alreadyStopped(by: UUID?, at: Date)  // swiftlint:disable:this identifier_name
  case invalidEntry(CorrectionError)
  case needsFirstUnlock
  case notConfirmed
}

enum CareLog {
  /// Simulator UI tests may backdate a synthetic save; every other build keeps `date`.
  static func eventDate(_ date: Date, for kind: CareEvent.Kind, in journal: Journal) -> Date {
    #if DEBUG && targetEnvironment(simulator)
      return SyntheticSaveScenario.current?.eventDate(date, for: kind, in: journal) ?? date
    #else
      return date
    #endif
  }

  static func saveBottle(
    amount: Volume?, milk: MilkType?, at date: Date = Date(), journal: isolated Journal,
    publisher: SnapshotPublisher = .live, author: UUID? = nil,
    protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable
  ) async -> CommitResult {
    do {
      return try saveBottleVerified(
        (amount, milk), at: date, journal: journal, publisher: publisher, author: author)
    } catch {
      let available = await protectedDataAvailable()
      return needsFirstUnlock(error, protectedDataAvailable: available)
        ? .needsFirstUnlock : .notConfirmed
    }
  }

  static func saveBottleVerified(
    _ bottle: (amount: Volume?, milk: MilkType?), at date: Date, journal: isolated Journal,
    publisher: SnapshotPublisher, author: UUID?
  ) throws -> CommitResult {
    try CareJournal.prepareForEdits(journal)
    let choice = try bottle.milk ?? Core.Summary(events: journal.load()).lastMilkType
    try journal.append(
      CareEvent(date: date, kind: .bottle(amount: bottle.amount, milk: choice), by: author))
    _ = try? load(journal: journal, publisher: publisher)
    return .saved
  }

  static func stopObserved(
    nursingID: UUID?, pumpID: UUID?, at date: Date, journal: isolated Journal,
    publisher: SnapshotPublisher, author: UUID? = nil
  ) throws -> [CareEvent] {
    try CareJournal.prepareForEdits(journal)
    let stops = try journal.stopObserved(
      nursingID: nursingID, pumpID: pumpID, at: date, author: author)
    if !stops.isEmpty { _ = try? load(journal: journal, publisher: publisher) }
    return stops
  }

  // Enqueue in journal order so a later shortcut save cannot be overwritten.
  static func load(
    journal: isolated Journal, recovering event: CareEvent? = nil, publisher: SnapshotPublisher?,
    localWrite: CareEvent? = nil
  ) throws -> [CareEvent] {
    let history = try journal.loadWithNewerEntries(recovering: event)
    let events = history.events
    if event.map(events.contains) ?? true {
      publisher?.publish(events, newerEntries: history.newerEntries)
      if journal === CareJournal.shared { publisher?.publishTimers(events, localWrite: localWrite) }
    }
    return events
  }

  static func commit(
    _ event: CareEvent, expecting value: Entry? = nil, journal: isolated Journal,
    publisher: SnapshotPublisher = .live,
    protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable
  ) async -> CommitResult {
    do {
      return try commitVerified(event, expecting: value, journal: journal, publisher: publisher)
    } catch {
      let available = await protectedDataAvailable()
      return needsFirstUnlock(error, protectedDataAvailable: available)
        ? .needsFirstUnlock : .notConfirmed
    }
  }

  static func commitVerified(
    _ event: CareEvent, expecting value: Entry? = nil, journal: isolated Journal,
    publisher: SnapshotPublisher
  ) throws -> CommitResult {
    do {
      try CareJournal.prepareForEdits(journal)
      #if DEBUG && targetEnvironment(simulator)
        let fault = SyntheticSaveScenario.current?.takeFault(for: event, in: journal)
        if fault == .beforeAppend { return .notConfirmed }
      #endif
      let outcome = try journal.append(event, expecting: value)
      #if DEBUG && targetEnvironment(simulator)
        if fault == .afterAppend { return .notConfirmed }
      #endif
      if case .alreadyStopped(let author, let end) = outcome {
        return .alreadyStopped(by: author, at: end)
      }
      _ = try? load(journal: journal, publisher: publisher, localWrite: event)
      return .saved
    } catch JournalError.invalidCorrection(let reason) {
      return .invalidEntry(reason)
    } catch JournalError.invalidGrowth {
      return .invalidEntry(.invalidGrowth)
    } catch JournalError.invalidNote {
      return .invalidEntry(.invalidNote)
    } catch JournalError.invalidNursingTransition {
      // Stay on the journal actor so another entry cannot change the reason for rejection.
      guard let open = try Core.Summary(events: journal.load()).openNursing else {
        return .notRunning
      }
      if case .nursingStart = event.kind { return .alreadyRunning(open) }
      return .feedChanged
    } catch JournalError.invalidPumpTransition {
      guard let open = try Core.Summary(events: journal.load()).openPump else {
        return .notRunning
      }
      if case .pumpStart = event.kind { return .alreadyRunning(open) }
      return .feedChanged
    } catch JournalError.invalidStopUndo {
      return .feedChanged
    }
  }

  @MainActor static func protectedDataAvailable() -> Bool {
    #if canImport(UIKit)
      UIApplication.shared.isProtectedDataAvailable
    #else
      true
    #endif
  }

  static func needsFirstUnlock(_ error: any Error, protectedDataAvailable: Bool) -> Bool {
    guard !protectedDataAvailable else { return false }
    let error = error as NSError
    if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError, isAccessDenied(cause) {
      return true
    }
    return isAccessDenied(error)
  }

  private static func isAccessDenied(_ error: NSError) -> Bool {
    switch (error.domain, error.code) {
    case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue),
      (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
      (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
      return true
    default:
      return false
    }
  }
}
