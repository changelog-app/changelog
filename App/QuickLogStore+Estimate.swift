import Combine

extension QuickLogStore {
  func observeEstimatePreferences(on publisher: SnapshotPublisher) -> AnyCancellable? {
    publisher.observePreferences { [weak self] in
      Task { @MainActor in await self?.refreshEstimate() }
    }
  }

  func resumePendingEstimateRefresh() {
    if phase == .ready && refreshPending {
      refreshPending = false
      Task { await refreshEstimate() }
    }
  }

  func refreshEstimate() async {
    updateEstimateClock()
    guard phase != .working else {
      refreshPending = true
      return
    }
    await refresh()
  }
}
