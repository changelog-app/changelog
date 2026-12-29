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

/// Settings, Offline beside it, and + stay in the bar at every depth of Today.
struct MainToolbar: ViewModifier {
  let store: QuickLogStore
  let flow: CaregiverFlow?
  let openSettings: () -> Void
  let openPicker: () -> Void
  let openCaregivers: () -> Void
  @Environment(PracticeLiveSync.self) private var live

  func body(content: Content) -> some View {
    content.toolbar {
      ToolbarItem(placement: .topBarLeading) {
        Button(action: openSettings) {
          Label("Settings", systemImage: "gearshape")
            .labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("settings")
        .accessibilityShowsLargeContentViewer { Label("Settings", systemImage: "gearshape") }
      }
      if flow?.displayStatus(live: live).showsOfflineIcon == true {
        ToolbarItem(placement: .topBarLeading) {
          Button(action: openCaregivers) {
            Label("Offline, newer entries may be missing", systemImage: "icloud.slash")
              .labelStyle(.iconOnly)
          }
          .accessibilityIdentifier("offlineSync")
          .accessibilityShowsLargeContentViewer { Label("Offline", systemImage: "icloud.slash") }
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(action: openPicker) {
          Label("Log", systemImage: "plus")
            .labelStyle(.iconOnly)
            .frame(width: Pebble.Size.navButton, height: Pebble.Size.navButton)
        }
        .accessibilityLabel("Log")
        .accessibilityHint("Choose what to log")
        .accessibilityIdentifier("logAnything")
        .accessibilityShowsLargeContentViewer { Label("Log", systemImage: "plus") }
        .disabled(store.phase != .ready)
      }
    }
  }
}

struct SyncRetryNotice: View {
  let store: QuickLogStore
  let flow: CaregiverFlow?
  @Environment(PracticeLiveSync.self) private var live
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let status = flow?.displayStatus(live: live)
    let failed = status?.reportState == .failed && status?.retry != nil
    let journalFailed =
      store.aggregateSyncStatus == .failed
      || (store.syncEnabled && store.catchUpFailed)
    if status?.showsOfflineIcon != true, failed || journalFailed {
      Button {
        Task {
          if let flow, status?.retry != nil {
            await flow.retrySharing(live: live)
          } else {
            await store.retrySync()
          }
        }
      } label: {
        Label("Couldn’t sync. Tap to retry.", systemImage: "exclamationmark.circle")
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: Pebble.Size.minTapTarget)
      }
      .accessibilityIdentifier("retrySync")
      .buttonStyle(.plain)
      .font(Pebble.TypeStyle.meta)
      .foregroundStyle(palette.textSecondary)
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.bottom, Pebble.Spacing.sectionGapToday)
    }
  }
}

extension SharingStatus {
  private var lines: [String] {
    guard showsProblem else { return [] }
    if phase == .redeemedUnresolved { return ["You joined. Sync hasn’t started."] }
    return (lastSuccess.map { ["Last synced: \($0)"] } ?? []) + details
  }

  var settingsSubtitle: String { ([value] + lines).joined(separator: "\n") }

  var spokenValue: String { ([value] + lines).joined(separator: ". ") }

  fileprivate var announcement: String? {
    guard showsProblem else { return nil }
    if retry == .membership { return "Couldn’t check sharing. Retry available." }
    if phase == .redeemedUnresolved { return spokenValue }
    return ([value] + details).joined(separator: ". ")
  }

  private var symbol: String {
    if showsOfflineIcon { return "icloud.slash" }
    return showsProblem ? "exclamationmark.circle" : "person.2"
  }

  @MainActor func row<Trailing: View>(
    @ViewBuilder trailing: @escaping () -> Trailing
  ) -> some View {
    SettingsRow(
      title: "\(value)", symbol: symbol,
      subtitle: lines.isEmpty ? nil : lines.joined(separator: "\n"),
      trailing: trailing)
  }

  @MainActor func summaryRow(identifier: String) -> some View {
    row { EmptyView() }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(showsProblem ? "Sharing status" : value)
      .accessibilityValue(showsProblem ? spokenValue : "")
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
        guard visible, scenePhase == .active, !busy, let announcement else { return }
        AccessibilityNotification.Announcement(announcement).post()
      }
  }
}

struct SharingStatusRow: View {
  let flow: CaregiverFlow
  let status: SharingStatus
  let store: QuickLogStore

  var body: some View {
    SettingsTray(title: "Sharing") {
      if status.showsProblem, let member = flow.liveMembership {
        NavigationLink {
          CaregiverLiveStatus(flow: flow, member: member, store: store)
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
      NewerEntriesNotice(store: store)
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
          #if DEBUG && targetEnvironment(simulator)
            CaregiverQA.outage = false
          #endif
          await flow.retrySharing(live: live)
          retrying = false
        }
      }
      .disabled(retrying || flow.busy || flow.checkingMembership)
      .accessibilityIdentifier(retry.identifier)
    }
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
