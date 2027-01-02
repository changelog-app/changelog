import Foundation
import SentryWithoutUIKit

extension SentrySender {
  static func options(address: String, path: String, filter: ReportFilter) -> Options {
    let options = Options()
    options.dsn = address
    options.cacheDirectoryPath = path
    options.environment = ReportFilter.environment
    // A few days without a network. Older ones go first.
    options.maxCacheItems = 200
    options.shutdownTimeInterval = 0

    options.beforeSendWithHint = { event, hint in
      hint.attachments = []
      return ReportGate.isOpen ? filter.event(event) : nil
    }
    options.beforeSendMetric = { ReportGate.isOpen ? filter.metric($0) : nil }
    options.beforeSendLog = { ReportGate.isOpen ? filter.log($0) : nil }
    options.beforeBreadcrumb = { ReportGate.isOpen ? filter.crumb($0) : nil }
    // What the app times doesn't come through here: `ReportEnvelope`.
    options.beforeSendSpan = { _ in nil }

    // On: crashes, with their stack.
    options.enableCrashHandler = true
    // On: what iOS noted itself (MetricKit). Hangs, slow starts, and the app's end in the background, before this
    // started or for its memory. Not its daily numbers.
    options.experimental.metrickit.enabledDiagnosticReports = [
      .hang, .crash, .appLaunch, .memoryException,
    ]
    // On: what the app notes itself.
    options.enableLogs = true
    options.maxBreadcrumbs = 60

    options.sendDefaultPii = false
    options.enableMemoryIntrospection = false
    options.enableMetricKitRawPayload = false
    options.attachAllThreads = false
    options.enableAppHangTracking = false
    options.enableWatchdogTerminationTracking = false
    // It needs the variant with UIKit. The app says when it is on the screen.
    options.enableAutoSessionTracking = false
    options.sendClientReports = false
    options.enableScopePersistence = false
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
    options.enableSpotlight = false
    return options
  }
}
