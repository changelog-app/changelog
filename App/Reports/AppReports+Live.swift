import Core
import Foundation

extension AppReports {
  static let shared = AppReports(phone: live)
  /// The app's start, until Today can be used. Nil once that is measured or says nothing.
  static var launch: ContinuousClock.Instant?

  /// First thing in the app's start. Counts from when iOS started the process.
  static func launched() { launch = .now - (sinceProcessStart ?? .zero) }

  private static var sinceProcessStart: Duration? {
    // iOS can prepare the process long before anyone opens the app.
    guard ProcessInfo.processInfo.environment["ActivePrewarm"] != "1" else { return nil }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 else { return nil }
    let start = info.kp_proc.p_starttime
    let since = Date.now.timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6
    return since > 0 ? .seconds(since) : nil
  }

  /// Started in the background, for a push or a widget, and opened later: that time isn't a wait.
  static func checkLaunch() {
    if let launch, launch.duration(to: .now) > .seconds(5) { self.launch = nil }
  }

  private static var live: Phone {
    #if DEBUG && targetEnvironment(simulator)
      if let directory = QAHooks.directory { return qa(in: directory) }
    #endif
    let files = ReportFiles(directory: .applicationSupportDirectory.appending(path: "Reports"))
    #if DEBUG
      return Phone(sender: nil, files: files, cache: SentrySender.folder)
    #else
      return Phone(
        sender: address(in: Bundle.main.infoDictionary ?? [:]).map { SentrySender(address: $0) },
        files: files, cache: SentrySender.folder)
    #endif
  }

  /// Sentry calls it DSN. It says where reports go and is no secret. Empty turns all of this off.
  nonisolated static func address(in info: [String: Any]) -> String? {
    guard let address = info["ChangelogReportsAddress"] as? String,
      address.wholeMatch(
        of: /https:\/\/[0-9a-f]{32}@o[0-9]{1,20}\.ingest\.(us\.|de\.)?sentry\.io\/[0-9]{1,20}/)
        != nil
    else { return nil }
    return address
  }

  #if DEBUG && targetEnvironment(simulator)
    /// `-qaReports YES` asks and switches as with an address. Nothing is ever sent.
    private static func qa(in directory: URL) -> Phone {
      let asks = UserDefaults.standard.bool(forKey: "qaReports")
      return Phone(
        sender: asks ? SilentSender() : nil,
        files: ReportFiles(directory: directory.appending(path: "Reports")),
        cache: directory.appending(path: "ReportsCache"),
        defaults: UserDefaults(suiteName: directory.lastPathComponent) ?? .standard)
    }

    private struct SilentSender: ReportSender {
      func start(_ consent: ReportFiles.Consent, logSize: ReportDay.LogSize) async {}
      func send(_ days: [ReportDay]) {}
      func stop() {}
    }
  #endif
}

extension ShortcutEnvironment {
  @MainActor static func fromSiri() -> Self {
    AppReports.shared.use(.siri)
    return live
  }

  @MainActor static func fromWidget() -> Self {
    AppReports.shared.use(.widget)
    return live
  }
}
