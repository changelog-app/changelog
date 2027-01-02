import Core
import Foundation

/// One thing the app said about itself, and when.
struct ReportSaid: Sendable {
  var item: ReportItem
  let time: Date
  /// What ran meanwhile, for something that was timed.
  var profile: ReportProfile?
}

/// Where reports go after a yes. Only `SentrySender` and `ReportProfiler` know Sentry.
protocol ReportSender: AnyObject, Sendable {
  @MainActor func start(_ consent: ReportFiles.Consent) async
  /// - Parameter times: How often a problem happened since the last report about it.
  func send(_ said: ReportSaid, times: Int)
  /// The app is on the screen, or left it. Leaving, what waits goes out.
  func screen(_ isOpen: Bool)
  /// Nothing leaves after this, and nothing that waited stays.
  @MainActor func stop()
}

/// Every request to Sentry passes here. Closed, it fails on the iPhone: closing the SDK would send what waits first.
final class ReportGate: URLProtocol {
  nonisolated(unsafe) private static var open = false
  private static let lock = NSLock()

  static var isOpen: Bool {
    get { lock.withLock { open } }
    set { lock.withLock { open = newValue } }
  }

  override static func canInit(with request: URLRequest) -> Bool { !isOpen }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
  }
  override func stopLoading() {}
}
