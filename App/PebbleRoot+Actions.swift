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
    if scenePhase == .active {
      AccessibilityNotification.Announcement(savedAnnouncement(event)).post()
    }
    #if DEBUG && targetEnvironment(simulator)
      if SyntheticSaveScenario.current?.keepSavedBanner == true { return }
    #endif
    do {
      try await Task.sleep(for: store.message?.duration ?? .zero)
    } catch {
      return
    }
    // VoiceOver and Switch Control keep the offer longer. The message ends with it.
    if store.activeUndo?.id != event.id { store.dismissSaved(event.id) }
  }

  private func savedAnnouncement(_ event: CareEvent) -> AttributedString {
    if messages.isStepBack(event.id) {
      if case .stopUndone = event.kind { return AttributedString("Nursing resumed") }
      return AttributedString("Change undone")
    }
    return store.receipt.map { AttributedString($0.announcement) }
      ?? store.savedAnnouncement(for: event)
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

  /// One of the three pages: clear of the footer, and named for VoiceOver although no title shows.
  func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    content()
      .environment(\.footerHeight, footerSpace.controls)
      .background {
        Color.clear
          .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.bottom) {
            footerSpace.inset = $0
          }
          .ignoresSafeArea(.keyboard, edges: .bottom)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(title)
  }

  var isErasing: Bool { account.service?.isErasing == true }

  var canAdd: Bool { store.phase == .ready && !isErasing }

  var isLogBusy: Bool { isErasing || store.phase == .working }

  /// The opened page has no visible title, and focus is wherever the link came from.
  func announcePage(_ hour: TimelineHour) {
    let title = routing.page == .today ? hour.pageTitle : routing.page.title
    AccessibilityNotification.Announcement(title).post()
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
    @ViewBuilder content: () -> Content
  ) -> some View {
    NavigationStack { content().clearOfFooter().background { PebbleBackground() } }
  }
}

extension TimelineHour {
  var pageTitle: String {
    (6..<20).contains(Calendar.current.component(.hour, from: start)) ? "Today" : "Tonight"
  }
}

extension UIApplication {
  private var root: UIViewController? {
    connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
  }

  var presentsSheet: Bool { root?.presentedViewController != nil }

  /// Also what a page opened by itself, like an alert or the file picker.
  func closeSheets() { root?.dismiss(animated: true) }
}
