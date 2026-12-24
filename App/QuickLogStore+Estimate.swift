import Combine
import Core
import Foundation

extension QuickLogStore {
  func observeWidgetPreferences() -> AnyCancellable? {
    publisher.observePreferenceChanges { [weak self] in
      guard let self, phase == .ready || phase == .working else { return }
      pendingWidgetRepublish = true
      flushWidgetPreferenceChange()
    }
  }

  func flushWidgetPreferenceChange() {
    guard phase == .ready, pendingWidgetRepublish else { return }
    pendingWidgetRepublish = false
    guard let summary, !events.isEmpty else { return }
    publisher.republishPreferences(summary, generatedAt: estimateNow)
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
