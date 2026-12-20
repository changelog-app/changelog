import Combine

extension QuickLogStore {
  func observeEstimatePreferences(on publisher: SnapshotPublisher) -> AnyCancellable? {
    publisher.observeEstimateChanges { [weak self] in
      guard let self, phase == .ready, let summary, !events.isEmpty else { return }
      publisher.republishEstimate(summary, generatedAt: estimateNow)
    }
  }

  func refreshEstimate() async {
    updateEstimateClock()
    await refresh()
  }
}
