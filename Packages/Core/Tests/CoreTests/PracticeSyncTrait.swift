import Core
import Testing

/// Covers the practice code that stays until its cleanup. The app no longer uses it.
struct PracticeSyncTrait: TestTrait, SuiteTrait, TestScoping {
  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
  ) async throws {
    try await SyncPolicy.$realDataOverride.withValue(false) { try await function() }
  }
}

extension Trait where Self == PracticeSyncTrait {
  static var practiceSync: Self { Self() }
}
