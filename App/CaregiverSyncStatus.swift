import Core
import SwiftUI

struct CaregiverLiveStatus: View {
  @Environment(PracticeLiveSync.self) private var live
  let flow: CaregiverFlow
  let member: CaregiverFlow.LiveMembership
  let store: QuickLogStore

  var body: some View {
    if flow.liveMembership == member {
      let status = flow.displayStatus(live: live)
      SettingsPage(title: "Sync status") {
        SettingsTray(title: "Shared log") {
          status.summaryRow(identifier: "caregiverSyncState")
          NewerEntriesNotice(store: store)
          if let retry = status.retry {
            SharingStatusRow.SharingRetryButton(flow: flow, retry: retry)
          }
          if let diagnostics = live.diagnostics(for: flow) {
            settingsLink("Diagnostics", symbol: "stethoscope") {
              SyncDiagnosticsPage(diagnostics: diagnostics)
            }
            .accessibilityIdentifier("caregiverSyncDiagnostics")
          }
        }
        if flow.clockMayBeOff(live: live) {
          Label(
            "This iPhone’s clock may be off. Check Date & Time in Settings.",
            systemImage: "clock.badge.exclamationmark"
          )
          .accessibilityIdentifier("caregiverClockWarning")
        }
        SettingsFootnote {
          Text("Synced means this iPhone has caught up. Your partner may still be offline.")
        }
      }
      .modifier(SharingAnnouncement(status: status))
    } else {
      let text =
        flow.sharingEnded
        ? "Sharing ended. Entries stay on this iPhone." : "Sync status is unavailable."
      SettingsPage(title: "Sync status") {
        Text(text).accessibilityIdentifier("caregiverSyncStopped")
        NewerEntriesNotice(store: store)
      }
      .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
  }
}

private struct SyncDiagnosticsPage: View {
  let diagnostics: SyncDiagnostics
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    SettingsPage(title: "Diagnostics") {
      if diagnostics.serverMaybePaused {
        Label(
          "Sync server not responding (it may be paused)", systemImage: "exclamationmark.circle"
        )
        .accessibilityIdentifier("caregiverServerWarning")
      }
      item(
        "Last sync",
        diagnostics.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
      item("Pending entries", diagnostics.pendingCount.formatted())
      item("Held events", diagnostics.heldCount.formatted())
      item("Integrity conflicts", diagnostics.integrityConflictCount.formatted())
      item("Last error code", diagnostics.lastErrorCode ?? "None")
    }
  }

  private func item(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
      Text(value)
    }
    .padding(Pebble.Size.SettingsGroup.rowPadding)
    .frame(
      maxWidth: .infinity, minHeight: Pebble.Size.SettingsGroup.rowMinHeight, alignment: .leading
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value)
  }
}
