import Core
import Foundation
import Testing

@MainActor
struct EraseRequestsTests {
  @Test(arguments: [URLError.Code.notConnectedToInternet, .badServerResponse])
  func serverFailureReturnsUnconfirmed(_ code: URLError.Code) async {
    let requests = EraseRequests()
    let completed = await requests.attempt { throw URLError(code) }
    #expect(!completed)
    #expect(requests.settled)
  }

  @Test func timeoutDoesNotJoinUncooperativeRequest() async {
    let requests = EraseRequests(limit: .milliseconds(20))
    var suspended: CheckedContinuation<Void, Never>?
    let completed = await requests.attempt {
      await withCheckedContinuation { suspended = $0 }
    }
    #expect(!completed)
    #expect(!requests.settled)
    #expect(await requests.attempt {})
    #expect(!requests.settled)
    suspended?.resume()
    while !requests.settled { await Task.yield() }
  }
}
