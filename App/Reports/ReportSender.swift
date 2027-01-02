import Core
import Foundation

/// Where reports go after a yes. Only `SentrySender` knows Sentry.
@MainActor
protocol ReportSender {
  func start(_ consent: ReportFiles.Consent, logSize: ReportDay.LogSize) async
  func send(_ days: [ReportDay])
  /// Nothing leaves after this, and nothing that waited stays.
  func stop()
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
