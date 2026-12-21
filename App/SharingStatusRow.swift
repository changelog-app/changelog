import Core
import SwiftUI

extension CaregiverFlow {
  func displayStatus(live: PracticeLiveSync) -> SharingStatus {
    #if DEBUG && targetEnvironment(simulator)
      if let qaSharingStatus { return qaSharingStatus }
    #endif
    return sharingStatus(live: live)
  }
}

extension SharingStatus {
  var aboutHealth: String { reportState == .off ? "Off" : health }

  fileprivate var lines: [String] { ["Last synced: \(lastSuccess)"] + details }

  var spokenValue: String { ([value] + lines).joined(separator: ". ") }

  fileprivate var announcement: String {
    if retry == .membership { return "Couldn’t check sharing. Retry available." }
    return ([value] + details).joined(separator: ". ")
  }

  fileprivate var symbol: String {
    switch reportState {
    case .off: "icloud.slash"
    case .waiting: retry == nil ? SyncStatus.waiting.symbol : "exclamationmark.icloud"
    case .failed: SyncStatus.failed.symbol
    case .synced: details.isEmpty ? SyncStatus.synced.symbol : "exclamationmark.icloud"
    }
  }
}

struct SharingAnnouncement: ViewModifier {
  let status: SharingStatus
  @Environment(\.scenePhase) private var scenePhase
  @State private var visible = false

  func body(content: Content) -> some View {
    content
      .onAppear { visible = true }
      .onDisappear { visible = false }
      .onChange(of: status.announcement) {
        guard visible, scenePhase == .active else { return }
        AccessibilityNotification.Announcement(status.announcement).post()
      }
  }
}

struct SharingStatusRow: View {
  let flow: CaregiverFlow
  let status: SharingStatus
  @Environment(PracticeLiveSync.self) private var live
  @State private var retrying = false

  var body: some View {
    SettingsTray(title: SyncPolicy.realDataEnabled ? "Sharing" : "Today stays private") {
      if let member = flow.liveMembership {
        NavigationLink {
          destination(for: member)
        } label: {
          row { SettingsChevron() }
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .accessibilityLabel("Sync status")
        .accessibilityValue(status.spokenValue)
        .accessibilityIdentifier("caregiverSyncStatus")
        .id(member.join)
      } else {
        row { EmptyView() }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Sync status")
          .accessibilityValue(status.spokenValue)
          .accessibilityIdentifier("caregiverSharingStatus")
      }
      if let retry = status.retry {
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
    .modifier(SharingAnnouncement(status: status))
  }

  private func row<Trailing: View>(@ViewBuilder trailing: @escaping () -> Trailing) -> some View {
    SettingsRow(
      title: "\(status.value)", symbol: status.symbol,
      subtitle: status.lines.joined(separator: "\n"), trailing: trailing)
  }

  @ViewBuilder private func destination(for member: CaregiverFlow.LiveMembership) -> some View {
    #if DEBUG && targetEnvironment(simulator)
      let outage = QAHooks.enabled && UserDefaults.standard.bool(forKey: "qaSyncOutage")
      if outage, let journal = try? flow.practiceJournal(for: member) {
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
