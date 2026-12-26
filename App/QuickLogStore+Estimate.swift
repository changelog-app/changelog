import Combine
import Core
import Foundation

extension QuickLogStore {
  func journalNow(tick: Date) -> Date { max(tick, estimateNow) }

  func observeWidgetPreferences() -> AnyCancellable? {
    publisher.observePreferenceChanges { [weak self] in
      guard let self, phase == .ready || phase == .working else { return }
      pendingWidgetRepublish = true
      flushWidgetPreferenceChange()
    }
  }

  func flushWidgetPreferenceChange() {
    guard phase == .ready || phase == .unavailable, pendingWidgetRepublish else { return }
    pendingWidgetRepublish = false
    guard !events.isEmpty else { return }
    // An unreadable journal can refresh only the already verified widget projection.
    publisher.republishPreferences(
      phase == .ready ? summary : nil, newerEntries: newerEntries, generatedAt: estimateNow)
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
