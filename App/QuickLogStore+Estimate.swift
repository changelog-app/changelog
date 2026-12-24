import Combine
import Core
import Foundation

extension QuickLogStore {
  func journalNow(tick: Date) -> Date { max(tick, estimateNow) }

  func observeEstimatePreferences(on publisher: SnapshotPublisher) -> AnyCancellable? {
    publisher.observeEstimateChanges { [weak self] in
      guard let self, phase == .ready, let summary, !events.isEmpty else { return }
      publisher.republishEstimate(summary, generatedAt: estimateNow)
    }
  }

  func refreshAtNextFeedStart() async {
    guard let start = summary?.nextFeedStart(after: estimateNow) else { return }
    try? await Task.sleep(for: .seconds(max(0, start.timeIntervalSinceNow)))
    guard !Task.isCancelled else { return }
    await refreshEstimate()
  }

  func refreshEstimate() async {
    updateEstimateClock()
    await refresh()
  }
}
