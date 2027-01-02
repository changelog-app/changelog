import Core
import Foundation

/// Where the time of a request went, as iOS measured it: the way there, the server's work with the way back, and the
/// answer itself. Nothing of what was asked.
final class ReportNetwork: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var measured: URLSessionTaskTransactionMetrics?

  static func data(
    for request: URLRequest, on session: URLSession
  ) async throws -> (Data, URLResponse) {
    guard Report.isTiming else { return try await session.data(for: request) }
    let network = ReportNetwork()
    defer { network.say() }
    return try await session.data(for: request, delegate: network)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    lock.withLock { measured = metrics.transactionMetrics.last }
  }

  private func say() {
    guard let measured = lock.withLock({ measured }) else { return }
    if !measured.isReusedConnection {
      Report.step(.connect, from: measured.fetchStartDate, to: measured.connectEndDate)
    }
    Report.step(.waitForAnswer, from: measured.requestStartDate, to: measured.responseStartDate)
    Report.step(.receive, from: measured.responseStartDate, to: measured.responseEndDate)
  }
}
