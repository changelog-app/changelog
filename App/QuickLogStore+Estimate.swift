import Combine
import Core
import Foundation

extension SnapshotPublisher {
  static func preferences(in defaults: UserDefaults) -> Preferences {
    let unit = defaults.string(forKey: "bottleVolumeUnit").flatMap(VolumeUnit.init(rawValue:))
    return Preferences(
      interval: defaults.object(forKey: "nextFeedIntervalMinutes") as? Int,
      mode: defaults.string(forKey: "nextFeedEstimateMode"),
      lastFixed: defaults.object(forKey: "nextFeedLastFixedMinutes") as? Int,
      volumeUnit: unit ?? .milliliters)
  }

  func observePreferenceChanges(
    _ changed: @escaping @MainActor @Sendable () -> Void
  ) -> AnyCancellable? {
    guard enabled else { return nil }
    let changes: AnyPublisher<Preferences, Never> = NotificationCenter.default
      .publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main)
      .map { (_: Notification) -> Preferences in preferences() }
      .eraseToAnyPublisher()
    return changes.prepend(preferences()).removeDuplicates().dropFirst()
      .sink { (_: Preferences) in MainActor.assumeIsolated { changed() } }
  }
}

extension QuickLogStore {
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
    publisher.republishPreferences(phase == .ready ? summary : nil, generatedAt: estimateNow)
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
