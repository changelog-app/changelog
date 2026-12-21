import Core
import SwiftUI

struct CaregiverLiveStatus: View {
  @Environment(PracticeLiveSync.self) private var live
  let sharingEnded: Bool

  var body: some View {
    CaregiverSyncStatus(
      diagnostics: live.diagnostics, sharingEnded: sharingEnded, ready: live.ready,
      entries: live.entries,
      saveMessage: live.saveMessage, addEntry: live.addPracticeEntry,
      addTimer: live.addPracticeTimer, retry: live.retry)
  }
}

private struct CaregiverSyncStatus: View {
  let diagnostics: SyncDiagnostics?
  var sharingEnded = false
  let ready: Bool
  let entries: [CareEvent]
  let saveMessage: String?
  let addEntry: @MainActor () async -> Void
  let addTimer: @MainActor (CareEvent.Kind) async -> Void
  let retry: @MainActor () async -> Void
  @State private var retrying = false
  @State private var adding = false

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
              .frame(minHeight: Pebble.Size.minTapTarget)
          }
          .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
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
            .frame(minHeight: Pebble.Size.minTapTarget)
        }
        .accessibilityIdentifier("practiceSyncDiagnostics")
      } else {
        Text("Sync status is unavailable.")
      }
      if ready && !SyncPolicy.realDataEnabled && !sharingEnded {
        practiceJournal
      }
    }
    .onChange(of: statusText) { _, value in
      if let value { AccessibilityNotification.Announcement(value).post() }
    }
    .onChange(of: saveMessage) {
      if let saveMessage { AccessibilityNotification.Announcement(saveMessage).post() }
    }
  }

  private func statusLine(_ diagnostics: SyncDiagnostics) -> some View {
    Label(statusText ?? diagnostics.status.text, systemImage: diagnostics.status.symbol)
      .font(Pebble.TypeStyle.rowTitle)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var practiceJournal: some View {
    let timeline = Timeline(events: entries)
    let rows = timeline.entries
    Text("Practice journal").font(.headline).accessibilityAddTraits(.isHeader)
    Text("New practice entries sync with your partner. Earlier samples stay on this iPhone.")
    Text(rows.count == 1 ? "1 practice entry" : "\(rows.count) practice entries")
      .accessibilityIdentifier("practiceEntryCount")
    if let latest = rows.max(by: { $0.value.date < $1.value.date }) {
      let date = latest.value.date
      TimelineView(.periodic(from: .now, by: 60)) { context in
        let age = FeedText.ago(date, now: context.date)
        let title = latest.value.logTitle(in: .milliliters)
        let spokenTitle = latest.value.logTitle(in: .milliliters, spoken: true)
        let spokenAge = FeedText.ago(date, now: context.date, spoken: true)
        let timestamp = date.formatted(date: .abbreviated, time: .shortened)
        VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) {
          Text("Latest entry: \(title)").accessibilityLabel("Latest entry: \(spokenTitle)")
          Text("\(timestamp) (\(age))")
            .font(Pebble.TypeStyle.meta)
            .accessibilityLabel("\(timestamp) (\(spokenAge))")
        }
        .accessibilityElement(children: .combine)
      }
    }
    Button("Log a practice wet diaper") {
      guard !adding else { return }
      adding = true
      Task {
        await addEntry()
        adding = false
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .disabled(adding)
    .accessibilityIdentifier("practiceAddEntry")
    if let open = timeline.openSessions.first(where: { $0.kind == .nursing }) {
      timerButton("Stop practice feed", kind: .nursingStop(startID: open.id))
    } else {
      timerButton("Start practice feed", kind: .nursingStart(side: nil))
      if let stop = latestFeedStop(in: timeline) {
        timerButton("Undo practice feed stop", kind: .stopUndone(stopID: stop))
      }
    }
    if let saveMessage { Text(saveMessage) }
  }

  private func latestFeedStop(in timeline: Timeline) -> UUID? {
    let sessions = timeline.entries.lazy.compactMap { timeline.session($0.id) }
    guard let latest = sessions.first(where: { $0.kind == .nursing }) else { return nil }
    return entries.first { timeline.undoReplacement(stopID: $0.id)?.id == latest.id }?.id
  }

  private func timerButton(_ title: LocalizedStringKey, kind: CareEvent.Kind) -> some View {
    Button(title) {
      guard !adding else { return }
      adding = true
      Task {
        await addTimer(kind)
        adding = false
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .disabled(adding)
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
    VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) {
      Text(title).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
      Text(value)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Pebble.Spacing.cardPaddingHorizontal)
    .pebbleRecessed(radius: Pebble.Radius.estimateBox)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value)
  }
}

#if DEBUG && targetEnvironment(simulator)
  struct CaregiverSyncStatusFixture: View {
    let journal: Journal
    @State private var entries: [CareEvent] = []
    @State private var message: String?
    @State private var recovered = false

    var body: some View {
      let sample = SyncDiagnostics(
        lastSync: Date(timeIntervalSince1970: 1_767_614_400),
        pendingCount: recovered ? 0 : entries.count,
        lastErrorCode: recovered ? nil : "503", serverMaybePaused: !recovered,
        clockSkewWarning: !recovered, status: recovered ? .synced : .failed)
      CaregiverSyncStatus(
        diagnostics: sample, ready: true, entries: entries,
        saveMessage: message, addEntry: { await addSample(.diaper(.wet)) }, addTimer: addSample,
        retry: { recovered = true }
      )
      .task { entries = (try? await journal.load()) ?? [] }
    }

    private func addSample(_ kind: CareEvent.Kind) async {
      let sample = CareEvent(kind: kind, by: SyncSession.youID)
      do {
        guard case .saved = try await journal.append(sample) else { return }
        entries = try await journal.load()
        message = PracticeLiveSync.practiceSaveConfirmation
      } catch {
        message = "Couldn’t verify the practice entry on this iPhone."
      }
    }
  }
#endif
