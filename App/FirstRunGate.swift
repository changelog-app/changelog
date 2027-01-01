import Core
import Foundation

/// What the introduction keeps between launches. Never an invite code, birth detail or account.
struct FirstRunState: Codable, Equatable {
  enum Page: String, Codable, CaseIterable {
    case welcome, practice, today, widgets, begin, bring, joined, imported, restored, units, details
    case reports
  }

  /// The server never confirmed a removal. Said once more before page 1.
  struct Warning: Codable, Equatable {
    var subject: FirstRunSubject
    var wasOwner: Bool?
  }

  var page: Page?
  /// How a log got here, once one did: Back from the setup pages leads there.
  var result: Page?
  /// The units came with a restored backup, so skipping the page must not replace them.
  var keepsUnits = false
  var finished = false
  /// A fresh start is due, but the last install's session may still be in the Keychain.
  var signsOut = false
  var warning: Warning?
}

enum FirstRunSubject: String, Codable { case phone, account }

struct FirstRunFile: Sendable {
  let directory: URL
  private var url: URL { directory.appending(path: "state.json") }

  static let live = Self(directory: URL.applicationSupportDirectory.appending(path: "FirstRun"))

  func read() throws -> FirstRunState? {
    guard try !LocalErase.isAbsent(url) else { return nil }
    return try JSONDecoder().decode(FirstRunState.self, from: Data(contentsOf: url))
  }

  func write(_ state: FirstRunState) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // A start that is due must be kept even before the first unlock, when the Keychain refuses too.
    let protection: Data.WritingOptions =
      state.signsOut ? .noFileProtection : .completeFileProtectionUntilFirstUserAuthentication
    try JSONEncoder().encode(state).write(to: url, options: [.atomic, protection])
  }

  func erase() throws { try LocalErase.remove(directory) }
}

enum FirstRunGate {
  enum Log { case absent, empty, entries, unreadable }

  enum Decision: Equatable {
    /// Something can't be read yet. Show Today, change nothing, look again later.
    case undecided
    case today
    /// A log from before the introduction existed: Today, now and always.
    case markFinished
    /// Entries were logged while a fresh start waited: Today, without the last install's session.
    case signOut
    case warning(FirstRunState.Warning)
    case resume(FirstRunState)
    case fresh
  }

  static func decide(
    blocked: Bool, state: () throws -> FirstRunState?, log: () -> Log
  ) -> Decision {
    if blocked { return .today }
    let saved: FirstRunState?
    do { saved = try state() } catch { return .undecided }
    if let warning = saved?.warning { return .warning(warning) }
    if saved?.finished == true { return .today }
    if var saved, let page = saved.page {
      if [.begin, .bring].contains(page), log() == .entries {
        // An import or restore was saved, but the app ended before it could say so.
        saved.page = .units
        saved.keepsUnits = true
      }
      return .resume(saved)
    }
    return switch log() {
    case .absent: .fresh
    // A saved state without a page: a start is due, and the app opened an empty log since.
    case .empty where saved != nil: .fresh
    case .entries where saved?.signsOut == true: .signOut
    case .empty, .entries: .markFinished
    case .unreadable: .undecided
    }
  }

  static func log(in directory: URL) -> Log {
    let journal = directory.appending(path: "CareJournal")
    do {
      if try LocalErase.isAbsent(journal) {
        let others = ["CaregiverMembership", "MembershipPracticeJournal"]
        let absent = try others.allSatisfy {
          try LocalErase.isAbsent(directory.appending(path: $0))
        }
        return absent ? .absent : .empty
      }
      let events = journal.appending(path: "events.jsonl")
      if try LocalErase.isAbsent(events) { return .empty }
      let size = try FileManager.default.attributesOfItem(atPath: events.path)[.size] as? Int
      return size ?? 0 > 0 ? .entries : .empty
    } catch {
      return .unreadable
    }
  }
}
