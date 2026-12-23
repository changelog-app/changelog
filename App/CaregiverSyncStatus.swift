import Core
import SwiftUI

struct CaregiverLiveStatus: View {
  @Environment(PracticeLiveSync.self) private var live
  let flow: CaregiverFlow
  let member: CaregiverFlow.LiveMembership

  var body: some View {
    let current = flow.liveMembership == member && live.ready
    CaregiverSyncStatus(
      diagnostics: current ? live.diagnostics(for: flow) : nil, sharingEnded: flow.sharingEnded,
      retry: live.retry)
  }
}

private struct CaregiverSyncStatus: View {
  let diagnostics: SyncDiagnostics?
  var sharingEnded = false
  let retry: @MainActor () async -> Void
  @State private var retrying = false

  private var statusText: String? {
    sharingEnded ? "Sharing ended. Entries stay on this iPhone." : diagnostics?.status.text
  }

  var body: some View {
    SettingsPage(title: "Sync status") {
      if sharingEnded {
        Text("Sharing ended. Entries stay on this iPhone.")
          .accessibilityIdentifier("practiceSyncState")
      } else if let diagnostics {
        if diagnostics.status == .failed {
          Button {
            guard !retrying else { return }
            retrying = true
            Task {
              await retry()
              retrying = false
            }
          } label: {
            statusLine(diagnostics)
              .padding(.horizontal, Pebble.Spacing.rowPaddingHorizontal)
              .frame(minHeight: Pebble.Size.SettingsGroup.rowMinHeight)
              .contentShape(Rectangle())
          }
          .buttonStyle(PebbleButtonStyle(drawsSurface: false))
          .disabled(retrying)
          .accessibilityIdentifier("practiceSyncRetry")
        } else {
          statusLine(diagnostics)
            .accessibilityIdentifier("practiceSyncState")
        }
        if diagnostics.clockSkewWarning {
          Label(
            "This iPhone's clock may be off. Check Date & Time in Settings.",
            systemImage: "clock.badge.exclamationmark"
          )
          .accessibilityIdentifier("practiceClockWarning")
        }
        NavigationLink {
          SyncDiagnosticsPage(diagnostics: diagnostics)
        } label: {
          Label("Diagnostics", systemImage: "stethoscope")
            .frame(minHeight: Pebble.Size.SettingsGroup.rowMinHeight)
        }
        .accessibilityIdentifier("practiceSyncDiagnostics")
      } else {
        Text("Sync status is unavailable.")
      }
    }
    .onChange(of: statusText) { _, value in
      if let value { AccessibilityNotification.Announcement(value).post() }
    }
  }

  private func statusLine(_ diagnostics: SyncDiagnostics) -> some View {
    Label(statusText ?? diagnostics.status.text, systemImage: diagnostics.status.symbol)
      .font(Pebble.TypeStyle.rowTitle)
      .fixedSize(horizontal: false, vertical: true)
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
        .accessibilityIdentifier("practiceServerWarning")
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

#if DEBUG && targetEnvironment(simulator)
  // Launch: remove (sync-design §15).
  struct CaregiverSyncStatusFixture: View {
    let journal: Journal
    @State private var pendingCount = 0
    @State private var recovered = false

    var body: some View {
      if !SyncPolicy.realDataEnabled {
        let sample = SyncDiagnostics(
          lastSync: Date(timeIntervalSince1970: 1_767_614_400),
          pendingCount: recovered ? 0 : pendingCount,
          lastErrorCode: recovered ? nil : "503", serverMaybePaused: !recovered,
          clockSkewWarning: !recovered, status: recovered ? .synced : .failed)
        CaregiverSyncStatus(diagnostics: sample, retry: { recovered = true })
          .task { pendingCount = (try? await journal.load().count) ?? 0 }
      }
    }
  }
#endif
