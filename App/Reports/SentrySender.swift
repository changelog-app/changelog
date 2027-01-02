import Core
import Foundation
@preconcurrency import SentryWithoutUIKit

/// Sentry with everything off that it would do by itself, except noting crashes and reading those iOS noted.
@MainActor
final class SentrySender: ReportSender {
  nonisolated static let folder = URL.cachesDirectory.appending(path: "Reports")
  /// Sentry's notes about itself. It puts them here wherever its folder is, and never sends them.
  nonisolated static let log = URL.cachesDirectory.appending(path: "async.log")
  nonisolated static let traces = [folder, log]

  private let address: String
  private let folder: URL
  private let protocols: [AnyClass]
  /// Asking a Sentry that never ran would already set it up.
  private var hasRun = false
  /// One for good. Sentry asks it for more while it closes, and would crash on one that has ended.
  private lazy var session = URLSession(configuration: Self.network(protocols))
  /// The yes to work for, nil when off.
  private var wanted: UUID?
  private var starting: Task<Void, Never>?

  /// `protocols` let a test answer in place of Sentry's server.
  init(
    address: String, folder: URL = SentrySender.folder, protocols: [AnyClass] = []
  ) {
    self.address = address
    self.folder = folder
    self.protocols = protocols
  }

  /// One start at a time. Off and on again within a moment, the older one could end last and bring back the deleted ID.
  func start(_ consent: ReportFiles.Consent, logSize: ReportDay.LogSize) async {
    wanted = consent.id
    let start = Task { [last = starting] in
      await last?.value
      if wanted == consent.id { await run(consent, logSize: logSize) }
    }
    starting = start
    await start.value
  }

  private func run(_ consent: ReportFiles.Consent, logSize: ReportDay.LogSize) async {
    let filter = ReportFilter(consent, logSize: logSize)
    if hasRun { SentrySDK.close() }
    hasRun = true
    ReportGate.isOpen = true
    let (address, path, session) = (address, folder.path, session)
    // It reads and writes files first. Only its last part needs the main thread, and queues there by itself.
    await Task.detached(priority: .utility) {
      let options = Self.options(address: address, path: path, filter: filter)
      options.urlSession = session
      SentrySDK.start(options: options)
    }.value
  }

  nonisolated static func network(_ protocols: [AnyClass]) -> URLSessionConfiguration {
    let network = URLSessionConfiguration.ephemeral
    network.protocolClasses = [ReportGate.self] + protocols + (network.protocolClasses ?? [])
    network.urlCache = nil
    network.httpCookieStorage = nil
    // Else iOS names the languages of this iPhone in every request.
    network.httpAdditionalHeaders = ["Accept-Language": "*"]
    return network
  }

  func send(_ days: [ReportDay]) {
    guard ReportGate.isOpen else { return }
    for day in days { add(day) }
    // Else it waits five seconds, and the app may be gone by then.
    SentrySDK.flush(timeout: 0)
  }

  private func add(_ day: ReportDay) {
    var noted: [String: SentryAttributeValue] = [
      ReportFilter.Noted.app: day.version.app, ReportFilter.Noted.system: day.version.system,
    ]
    noted[ReportFilter.Noted.logSize] = day.logSize?.rawValue
    for feature in day.features {
      SentrySDK.metrics.count(
        ReportFilter.used, value: 1,
        options: SentryMetricOptions(
          attributes: noted.merging(["feature": feature.rawValue]) { $1 }, timestamp: day.date))
    }
    for time in day.summary {
      let unit: SentryUnit = time.speed == .listScroll ? .generic("ms_per_s") : .millisecond
      for (ofDay, value) in [
        (ReportFilter.OfDay.usual, time.usual), (ReportFilter.OfDay.slowest, time.slowest),
      ] {
        SentrySDK.metrics.distribution(
          ReportFilter.speed + time.speed.rawValue, value: Double(value),
          options: SentryMetricOptions(
            unit: unit, attributes: noted.merging(["of_day": ofDay]) { $1 }, timestamp: day.date))
      }
    }
  }

  func stop() {
    ReportGate.isOpen = false
    wanted = nil
    if hasRun {
      // The gate stops only what hasn't begun.
      session.getAllTasks { for task in $0 { task.cancel() } }
      SentrySDK.close()
    }
    let traces = [folder, Self.log]
    guard traces.contains(where: { (try? LocalErase.isAbsent($0)) != true }) else { return }
    let remove = { @Sendable in for url in traces { try? LocalErase.remove(url) } }
    remove()
    // A last write can still be on its way in Sentry's own queue.
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
      if !ReportGate.isOpen { remove() }
    }
  }

  nonisolated static func options(address: String, path: String, filter: ReportFilter) -> Options {
    let options = Options()
    options.dsn = address
    options.cacheDirectoryPath = path
    options.environment = ReportFilter.environment
    options.maxCacheItems = 20
    options.shutdownTimeInterval = 0

    options.beforeSendWithHint = { event, hint in
      hint.attachments = []
      return ReportGate.isOpen ? filter.event(event) : nil
    }
    options.beforeSendMetric = { ReportGate.isOpen ? filter.metric($0) : nil }
    options.beforeSendSpan = { _ in nil }
    options.beforeSendLog = { _ in nil }
    options.beforeBreadcrumb = { _ in nil }

    // On: crashes, with their stack.
    options.enableCrashHandler = true
    // On: hangs, and crashes before this started or in the background. iOS notes both (MetricKit). Not its daily
    // numbers: they hold one value for each time the app was opened.
    options.experimental.metrickit.enabledDiagnosticReports = [.hang, .crash]

    options.sendDefaultPii = false
    options.enableMemoryIntrospection = false
    options.enableMetricKitRawPayload = false
    options.attachAllThreads = false
    options.enableAppHangTracking = false
    options.enableWatchdogTerminationTracking = false
    // A session says when the app was opened.
    options.enableAutoSessionTracking = false
    options.sendClientReports = false
    options.enableScopePersistence = false
    options.maxBreadcrumbs = 0
    options.enableAutoBreadcrumbTracking = false
    options.enableNetworkBreadcrumbs = false
    options.enableSwizzling = false
    options.enableNetworkTracking = false
    options.enableCaptureFailedRequests = false
    options.enableGraphQLOperationTracking = false
    options.tracePropagationTargets = []
    options.enablePropagateTraceparent = false
    options.enableAutoPerformanceTracing = false
    options.enablePersistingTracesWhenCrashing = false
    options.enableFileIOTracing = false
    options.enableDataSwizzling = false
    options.enableFileManagerSwizzling = false
    options.enableCoreDataTracing = false
    options.tracesSampleRate = 0
    options.enableLogs = false
    options.enableSpotlight = false
    return options
  }
}
