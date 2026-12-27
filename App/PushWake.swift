import Core

@MainActor
enum PushWake {
  static func restoreTimerObservers(state: AccountState, journal: Journal) async {
    guard state == .signedOut else { return }
    await FeedTimers.endUnmatched(in: journal)
  }

  static func fetch(
    state: AccountState, journal: Journal, synchronize: () async -> PracticeLiveSync.FetchResult
  ) async -> PracticeLiveSync.FetchResult {
    if state == .signedOut {
      await restoreTimerObservers(state: state, journal: journal)
      return .noData
    }
    return await synchronize()
  }
}
