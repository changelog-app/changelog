import Foundation

public enum PhoneRemoval: String, Codable, Sendable {
  case removed, unconfirmed, notRegistered
}

/// A task group waits for cancelled children. Erase must also return when a request ignores cancellation.
@MainActor
public final class EraseRequests {
  private var pending = 0
  public var settled: Bool { pending == 0 }
  private let limit: Duration

  public init(limit: Duration = .seconds(5)) { self.limit = limit }

  public func attempt(_ request: @escaping @MainActor () async throws -> Void) async -> Bool {
    let (results, reply) = AsyncStream<Bool>.makeStream()
    pending += 1
    let work = Task {
      defer { pending -= 1 }
      do {
        try await request()
        reply.yield(true)
      } catch {
        reply.yield(false)
      }
    }
    let timeout = Task {
      try await Task.sleep(for: limit)
      reply.yield(false)
    }
    defer {
      reply.finish()
      timeout.cancel()
      work.cancel()
    }
    var iterator = results.makeAsyncIterator()
    return await iterator.next() ?? false
  }
}
