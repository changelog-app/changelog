import Core
import SwiftUI

extension CaregiverFlow {
  func displayStatus(live: PracticeLiveSync) -> SharingStatus {
    #if DEBUG && targetEnvironment(simulator)
      if let status = qaSharingStatus(live: live) { return status }
    #endif
    return sharingStatus(live: live)
  }
}

extension SharingStatus {
  var aboutHealth: String { reportState == .off ? "Off" : health }

  private var lines: [String] {
    if phase == .redeemedUnresolved { return ["You joined. Sync hasn’t started."] }
    return ["Last synced: \(lastSuccess)"] + details
  }

  var spokenValue: String { ([value] + lines).joined(separator: ". ") }

  fileprivate var announcement: String {
    if retry == .membership { return "Couldn’t check sharing. Retry available." }
    if phase == .redeemedUnresolved { return spokenValue }
    return ([value] + details).joined(separator: ". ")
  }

  private var symbol: String {
    switch reportState {
    case .off: "icloud.slash"
    case .waiting: retry == nil ? SyncStatus.waiting.symbol : "exclamationmark.icloud"
    case .failed: SyncStatus.failed.symbol
    case .synced: details.isEmpty ? SyncStatus.synced.symbol : "exclamationmark.icloud"
    }
  }

  @MainActor func row<Trailing: View>(
    @ViewBuilder trailing: @escaping () -> Trailing
  ) -> some View {
    SettingsRow(
      title: "\(value)", symbol: symbol, subtitle: lines.joined(separator: "\n"),
      trailing: trailing)
  }

  @MainActor func summaryRow(identifier: String) -> some View {
    row { EmptyView() }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Sync status")
      .accessibilityValue(spokenValue)
      .accessibilityIdentifier(identifier)
  }
}

struct SharingAnnouncement: ViewModifier {
  let status: SharingStatus
  var failure: String?
  var busy = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var visible = false

  func body(content: Content) -> some View {
    content
      .onAppear { visible = true }
      .onDisappear { visible = false }
      .onChange(of: failure ?? status.announcement) { _, announcement in
        guard visible, scenePhase == .active, !busy else { return }
        AccessibilityNotification.Announcement(announcement).post()
      }
  }
}

struct SharingStatusRow: View {
  let flow: CaregiverFlow
  let status: SharingStatus

  var body: some View {
    SettingsTray(title: SyncPolicy.realDataEnabled ? "Sharing" : "Today stays private") {
      if let member = flow.liveMembership {
        NavigationLink {
          destination(for: member)
        } label: {
          status.row { SettingsChevron() }
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .accessibilityLabel("Sync status")
        .accessibilityValue(status.spokenValue)
        .accessibilityIdentifier("caregiverSyncStatus")
        .id(member.join)
      } else {
        status.summaryRow(identifier: "caregiverSharingStatus")
      }
      if let retry = status.retry {
        SharingRetryButton(flow: flow, retry: retry)
      }
    }
    .modifier(SharingAnnouncement(status: status))
  }

  struct SharingRetryButton: View {
    let flow: CaregiverFlow
    let retry: SharingStatus.Retry
    @Environment(PracticeLiveSync.self) private var live
    @State private var retrying = false

    var body: some View {
      settingsButton(retry == .pass ? "Retry now" : "Retry", symbol: "arrow.clockwise") {
        retrying = true
        Task {
          await flow.retrySharing(live: live)
          retrying = false
        }
      }
      .disabled(retrying || flow.busy || flow.checkingMembership)
      .accessibilityIdentifier(retry.identifier)
    }
  }

  @ViewBuilder private func destination(for member: CaregiverFlow.LiveMembership) -> some View {
    #if DEBUG && targetEnvironment(simulator)
      if let journal = CaregiverQA.outageJournal(flow: flow, member: member) {
        CaregiverSyncStatusFixture(journal: journal)
      } else {
        CaregiverLiveStatus(flow: flow, member: member)
      }
    #else
      CaregiverLiveStatus(flow: flow, member: member)
    #endif
  }
}

extension SharingStatus.Retry {
  fileprivate var identifier: String {
    switch self {
    case .membership: "caregiverRetryMembership"
    case .roster: "caregiverRetryRoster"
    case .pass: "caregiverRetrySync"
    }
  }
}
