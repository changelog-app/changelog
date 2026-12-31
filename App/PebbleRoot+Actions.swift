import Core
import SwiftUI
import UIKit

extension PebbleRoot {
  static let voiceOverStatusChanged = UIAccessibility.voiceOverStatusDidChangeNotification
  static let switchControlStatusChanged =
    UIAccessibility.switchControlStatusDidChangeNotification

  func updateUndoAccessibility() {
    store.updateUndoPresentation(
      visible: true,
      assistiveTechnology: UIAccessibility.isVoiceOverRunning
        || UIAccessibility.isSwitchControlRunning)
  }

  func announceSyncFailure(_ status: SyncStatus?) {
    guard scenePhase == .active, status == .failed else { return }
    AccessibilityNotification.Announcement("Couldn't sync. Tap to retry.").post()
  }

  func announceFailedSave() {
    guard scenePhase == .active, store.phase == .ready, store.banner == nil,
      let event = store.failures.last
    else { return }
    AccessibilityNotification.Announcement(
      "\(event.failedTitle). Your entry is kept on this screen. Retry or discard."
    ).post()
  }

  func showSavedBanner() async {
    guard case .saved(let event) = store.banner else { return }
    let receipt = routing.page == .today ? store.receipt : nil
    if scenePhase == .active {
      AccessibilityNotification.Announcement(
        receipt.map { AttributedString($0.announcement) } ?? store.savedAnnouncement(for: event)
      ).post()
    }
    #if DEBUG && targetEnvironment(simulator)
      if SyntheticSaveScenario.current?.keepSavedBanner == true { return }
    #endif
    do {
      try await Task.sleep(for: store.savedBannerDuration(for: event, receipt: receipt))
      store.dismissSaved(event.id)
    } catch {}
  }

  func announceBannerFailure() {
    if store.phase == .ready { lastFailureAnnouncement = nil }
    guard scenePhase == .active, let failureAnnouncement,
      lastFailureAnnouncement != failureAnnouncement
    else { return }
    AccessibilityNotification.Announcement(failureAnnouncement).post()
    lastFailureAnnouncement = failureAnnouncement
  }

  var membershipInterval: Duration {
    #if DEBUG && targetEnvironment(simulator)
      if CaregiverQA.pollForRemoval { return .seconds(1) }
    #endif
    return .seconds(300)
  }

  var erasePhoneAction: ErasePhoneAction? {
    guard let account = account.service, store.accountFiles != nil else { return nil }
    return { try await account.erasePhone() }
  }

  func withPinnedStop<Content: View>(
    includesSwitch: Bool, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(spacing: 0) {
      // Keep the sheet owner mounted. At standard sizes, clip outside the visible screen.
      content().clipShape(Rectangle().inset(by: typeSize.isAccessibilitySize ? 0 : -4096))
      if typeSize.isAccessibilitySize, store.summary?.openNursing != nil {
        RunningFeedAccessory(store: store, includesSwitch: includesSwitch).pinnedFeedTray()
      }
    }
  }

  private var failureAnnouncement: String? {
    switch store.banner {
    case .alreadyStopped(let author, let date): return alreadyStoppedMessage(by: author, at: date)
    case .staleStop(let message): return message
    case .rejected(let reason): return "Change not saved. \(reason)"
    case .unreadable: return "Can't read your journal. Reload it to keep logging."
    case .alreadySaved: return "Already saved. You can remove this entry in Today."
    default: return nil
    }
  }

  func navigation<Content: View>(
    _ palette: PebblePalette, @ViewBuilder content: () -> Content
  ) -> some View {
    NavigationStack {
      content()
        .background {
          PebbleBackground()
          NavigationTitleStyle(color: UIColor(palette.textPrimary))
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
  }
}
