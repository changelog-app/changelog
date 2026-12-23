import Core
import SwiftUI

// Launch: remove (sync-design §15).
struct PracticeJournalPage: View {
  @Environment(PracticeLiveSync.self) private var live
  let flow: CaregiverFlow
  let member: CaregiverFlow.LiveMembership

  var body: some View {
    SettingsPage(title: "Practice journal", spacing: Pebble.Size.SettingsGroup.sectionGap) {
      if !SyncPolicy.realDataEnabled, flow.liveMembership == member, !flow.sharingEnded {
        let status = flow.displayStatus(live: live)
        SettingsTray(title: "Today stays private") {
          status.summaryRow(identifier: "practiceJournalSyncStatus")
        }
        .modifier(SharingAnnouncement(status: status))
        journalContent
      }
    }
  }

  @ViewBuilder private var journalContent: some View {
    #if DEBUG && targetEnvironment(simulator)
      if let journal = CaregiverQA.outageJournal(flow: flow, member: member) {
        PracticeJournalFixture(journal: journal)
      } else {
        liveContent
      }
    #else
      liveContent
    #endif
  }

  @ViewBuilder private var liveContent: some View {
    if live.isReady(for: flow) {
      PracticeJournalContent(
        entries: live.entries, addEntry: live.addPracticeEntry, addTimer: live.addPracticeTimer)
    } else {
      SettingsFootnote { Text("Practice journal is unavailable.") }
    }
  }
}

private struct PracticeJournalContent: View {
  let entries: [CareEvent]
  let addEntry: @MainActor () async -> String?
  let addTimer: @MainActor (CareEvent.Kind) async -> String?
  @State private var adding = false
  @State private var feedback: Feedback?

  private struct Feedback {
    let id = UUID()
    let message: String
  }

  var body: some View {
    let timeline = Timeline(events: entries)
    SettingsTray(title: "Practice journal") {
      latestEntry(timeline)
      action("Log a practice wet diaper", symbol: "drop", perform: addEntry)
        .accessibilityIdentifier("practiceAddEntry")
      if let open = timeline.openSessions.first(where: { $0.kind == .nursing }) {
        action("Stop practice feed", symbol: "stop.circle") {
          await addTimer(.nursingStop(startID: open.id))
        }
      } else {
        action("Start practice feed", symbol: "timer") { await addTimer(.nursingStart(side: nil)) }
        if let stop = latestFeedStop(in: timeline) {
          action("Undo practice feed stop", symbol: "arrow.uturn.backward") {
            await addTimer(.stopUndone(stopID: stop))
          }
        }
      }
    }
    if let feedback {
      SettingsFootnote { Text(feedback.message) }
    }
    SettingsFootnote {
      Text(
        """
        Only new practice entries sync. Today stays on this iPhone. \
        Log a practice entry here, then find that same entry on the other phone.
        """)
    }
    .onChange(of: feedback?.id) {
      if let feedback { AccessibilityNotification.Announcement(feedback.message).post() }
    }
  }

  private func latestEntry(_ timeline: Timeline) -> some View {
    let rows = timeline.entries
    let count = rows.count == 1 ? "1 practice entry" : "\(rows.count) practice entries"
    let latest = rows.max(by: { $0.value.date < $1.value.date })?.value
    let title =
      latest.map { entry in
        let time = entry.date.formatted(date: .abbreviated, time: .shortened)
        return "\(entry.logTitle(in: .milliliters)) · \(time)"
      } ?? "No practice entries yet"
    return SettingsRow(
      title: "\(title)", symbol: "clock", subtitle: latest == nil ? count : "Latest · \(count)"
    ) {}
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(count)
    .accessibilityIdentifier("practiceEntryCount")
  }

  private func latestFeedStop(in timeline: Timeline) -> UUID? {
    let sessions = timeline.entries.lazy.compactMap { timeline.session($0.id) }
    guard let latest = sessions.first(where: { $0.kind == .nursing }) else { return nil }
    return entries.first { timeline.undoReplacement(stopID: $0.id)?.id == latest.id }?.id
  }

  private func action(
    _ title: String, symbol: String, perform: @escaping @MainActor () async -> String?
  ) -> some View {
    settingsButton(title, symbol: symbol) {
      guard !adding else { return }
      adding = true
      Task {
        feedback = await perform().map { Feedback(message: $0) }
        adding = false
      }
    }
    .disabled(adding)
  }
}

#if DEBUG && targetEnvironment(simulator)
  private struct PracticeJournalFixture: View {
    let journal: Journal
    @State private var entries: [CareEvent]?

    var body: some View {
      if !SyncPolicy.realDataEnabled {
        Group {
          if let entries {
            PracticeJournalContent(
              entries: entries, addEntry: { await addSample(.diaper(.wet)) }, addTimer: addSample)
          } else {
            ProgressView("Opening practice journal")
          }
        }
        .task { entries = (try? await journal.load()) ?? [] }
      }
    }

    private func addSample(_ kind: CareEvent.Kind) async -> String? {
      guard !SyncPolicy.realDataEnabled else { return nil }
      let sample = CareEvent(kind: kind, by: SyncSession.youID)
      do {
        guard case .saved = try await journal.append(sample) else { return nil }
        let events = try await journal.load()
        entries = events
        let starts = FeedTimerPlan.Projection.localStart(after: sample, in: events) != nil
        return PracticeLiveSync.practiceSaveMessage(
          for: kind, timer: starts ? CaregiverQA.practiceTimer : nil)
      } catch {
        return "Couldn’t verify the practice entry on this iPhone."
      }
    }
  }
#endif
