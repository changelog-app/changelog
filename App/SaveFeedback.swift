import SwiftUI

/// What the app says about a save: vibration, announcements, and how long the message stays. Reads the store by itself:
/// a save doesn't draw the root and its pages again.
struct SaveFeedback: ViewModifier {
  let root: PebbleRoot
  @State private var savedBanner = SavedBannerPresentation()

  func body(content: Content) -> some View {
    let store = root.store
    let active = root.scenePhase == .active
    content
      .sensoryFeedback(.success, trigger: store.savedCount)
      .sensoryFeedback(.warning, trigger: store.failedCount)
      .onChange(of: store.aggregateSyncStatus) { _, status in
        root.announceSyncFailure(status)
      }
      .onChange(of: store.failedCount) { root.announceFailedSave() }
      .task(id: savedBanner.taskID(savedCount: store.savedCount, active: active)) {
        guard active, !Task.isCancelled else { return }
        savedBanner.shownCount = store.savedCount
        await root.showSavedBanner()
      }
      .onChange(of: store.banner) { root.announceBannerFailure() }
      .modifier(ReportsWatch(root: root))
  }
}

/// Links wait while the log is busy, and + is off until it is ready. Each save starts and ends that.
struct LogBusyWatch: ViewModifier {
  let root: PebbleRoot

  func body(content: Content) -> some View {
    content
      .onChange(of: root.isLogBusy, initial: true) { root.routing.logBusy = $1 }
      .onChange(of: root.canAdd, initial: true) { root.routing.canAdd = $1 }
  }
}
