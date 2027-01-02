import Core
import Foundation

extension FirstRunProgress {
  static let shared = make()

  private static func make() -> FirstRunProgress {
    #if DEBUG && targetEnvironment(simulator)
      if let directory = QAHooks.directory { return qa(in: directory) }
    #endif
    let directory = URL.applicationSupportDirectory
    return FirstRunProgress(
      phone: Phone(
        file: .live, blocked: { isBlocked(in: directory) },
        log: { FirstRunGate.log(in: directory) },
        usUnits: { Locale.current.measurementSystem == .us }, forgetSession: PhoneCredentials.erase,
        asksReports: { AppReports.shared.asks })
    )
  }

  /// An erase or an account deletion that isn't finished comes first: Today says what to do.
  private static func isBlocked(in directory: URL) -> Bool {
    let deletion = directory.appending(path: "AccountRecovery/deletion.json")
    return PhoneErase.blocked || (try? LocalErase.isAbsent(deletion)) != true
  }

  #if DEBUG && targetEnvironment(simulator)
    /// Tests that aren't about the introduction start behind it. An erase still opens it.
    private static func qa(in directory: URL) -> FirstRunProgress {
      let file = FirstRunFile(directory: directory.appending(path: "FirstRun"))
      if !UserDefaults.standard.bool(forKey: "qaFirstRun"), (try? file.read()) == nil {
        try? file.write(FirstRunState(finished: true))
      }
      // The simulator's defaults outlive a test, so its region must not decide the next one's units.
      return FirstRunProgress(
        phone: Phone(
          file: file, blocked: { isBlocked(in: directory) },
          log: { FirstRunGate.log(in: directory) },
          usUnits: { UserDefaults.standard.bool(forKey: "qaFirstRunUS") }, forgetSession: {},
          asksReports: { AppReports.shared.asks }))
    }
  #endif
}
