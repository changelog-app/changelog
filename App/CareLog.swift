import Core
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

enum CareJournal {
  static let shared = Journal(
    url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "CareJournal/events.jsonl"))
}

enum CommitResult: Equatable, Sendable {
  case saved
  case alreadyRunning(CareEvent)
  case notRunning
  case feedChanged
  case invalidCorrection(CorrectionError)
  case needsFirstUnlock
  case notConfirmed
}

enum CareLog {
  static func saveBottle(
    amount: Volume?, milk: MilkType?, journal: isolated Journal
  ) async -> CommitResult {
    do {
      let choice = try milk ?? Summary(events: journal.load()).lastMilkType
      try journal.append(CareEvent(kind: .bottle(amount: amount, milk: choice)))
      return .saved
    } catch {
      return await needsFirstUnlock(error) ? .needsFirstUnlock : .notConfirmed
    }
  }

  static func commit(
    _ event: CareEvent, expecting value: Entry? = nil, journal: isolated Journal
  ) async -> CommitResult {
    do {
      do {
        try journal.append(event, expecting: value)
        return .saved
      } catch JournalError.invalidCorrection(let reason) {
        return .invalidCorrection(reason)
      } catch JournalError.invalidNursingTransition {
        // Stay on the journal actor so another entry cannot change the reason for rejection.
        guard let open = try Summary(events: journal.load()).openNursing else { return .notRunning }
        if case .nursingStart = event.kind { return .alreadyRunning(open) }
        return .feedChanged
      } catch JournalError.invalidPumpTransition {
        guard let open = try Summary(events: journal.load()).openPump else { return .notRunning }
        if case .pumpStart = event.kind { return .alreadyRunning(open) }
        return .feedChanged
      } catch JournalError.invalidStopUndo {
        return .feedChanged
      }
    } catch {
      return await needsFirstUnlock(error) ? .needsFirstUnlock : .notConfirmed
    }
  }

  @MainActor static func needsFirstUnlock(_ error: any Error) -> Bool {
    #if canImport(UIKit)
      needsFirstUnlock(error, protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
    #else
      false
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
